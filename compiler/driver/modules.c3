module c3slc::driver @private;
import std::collections::list, std::collections::map, std::io::path;
import c3slc, c3slc::syntax @public;

<* A set of paths in their absolute form (normal_path). *>
alias PathSet = HashMap{String, bool};

struct ModuleImport {
    String name;
    SourceSpan span;
}

struct FileHeader {
    Allocator allocator;
    List{String} modules;
    List{ModuleImport} imports;
}

struct IndexedFile {
    SourceId source;
    List{String} modules;
}

<* Index the library files and the search directories, then add to `files` every file that the files already in it
   import. An input replaces a library file or a file of a search directory with the same path, and a library file
   replaces a file of a search directory. An import that no file declares is an error. An import of the standard
   library is not looked up.
   @param allocator : "Allocator for the scratch data of the search."
   @param [&inout] sources : "The map that receives every indexed file."
   @param [&inout] diagnostics : "The list that receives the errors of the files in `files`."
   @param search_dirs : "The directories to search, recursively, for .c3sl and .c3i files."
   @param library : "Files of the map, such as files in memory, to search like the files of a directory."
   @param [&inout] files : "The input files on entry; the files of the compilation on return."
   @return "Nothing, or the fault of a directory listing or a file read." *>
fn void? collect_imports(
    Allocator allocator,
    SourceMap* sources,
    DiagnosticList* diagnostics,
    String[] search_dirs,
    SourceId[] library,
    List{SourceId}* files,
) {
    List{IndexedFile} index;
    index.init(allocator);
    defer destroy_index(&index);
    @pool() {
        PathSet replaced;
        replaced.tinit();
        add_paths(&replaced, sources, files.array_view());
        foreach (source : library) {
            if (replaced.has_key(normal_path(c3slc::source_file(sources, source).path))) continue;
            index.push({ .source = source, .modules = read_module_names(allocator, sources, source) });
        }
        add_paths(&replaced, sources, library);
        foreach (dir : search_dirs) {
            index_directory(
                allocator: allocator,
                sources:   sources,
                index:     &index,
                dir:       dir,
                replaced:  &replaced,
            )!;
        }
    };
    @pool() {
        List{String} declared;
        declared.tinit();
        List{ModuleImport} missing;
        missing.tinit();
        for (sz next = 0; next < files.len(); next++) {
            TokenList tokens = syntax::lex_source(
                allocator:   allocator,
                sources:     sources,
                source:      (*files)[next],
                diagnostics: diagnostics,
            );
            defer syntax::destroy_token_list(&tokens);
            FileHeader header = read_header(allocator, &tokens, diagnostics);
            defer destroy_header(&header);
            // An interface file can import a module that has only `.c3` files, such as a host module of a library.
            // The module is host-only for c3slc; a use of its declarations is an error of the checker.
            bool interface_file = !c3slc::source_file(sources, (*files)[next]).path.ends_with(".c3sl");
            foreach (name : header.modules) {
                declared.push(name.tcopy());
                add_module_files(
                    index:           &index,
                    name:            name,
                    with_submodules: false,
                    files:           files,
                );
            }
            foreach (&module_import : header.imports) {
                if (is_standard_module(module_import.name)) continue;
                bool found = add_module_files(
                    index:           &index,
                    name:            module_import.name,
                    with_submodules: true,
                    files:           files,
                );
                if (!found && !interface_file) {
                    missing.push({ .name = module_import.name.tcopy(), .span = module_import.span });
                }
            }
        }
        foreach (&module_import : missing) {
            if (declares(&declared, module_import.name)) continue;
            c3slc::report_error(
                diagnostics, module_import.span,
                "no file in the search directories declares the module '%s'", module_import.name);
        }
    };
}

<* True when a loaded file declares the module `name` or one of its sub-modules. *>
fn bool declares(List{String}* declared, String name) {
    foreach (module_name : *declared) {
        if (module_matches(module_name, name, true)) return true;
    }
    return false;
}

<* Read the `module` and `import` declarations of one file.
   @param allocator : "Allocator for the names in the header."
   @param [&in] tokens : "The tokens of the file."
   @param [&inout] diagnostics : "The list that receives the errors of the declarations."
   @return "The header. Free it with destroy_header." *>
fn FileHeader read_header(Allocator allocator, TokenList* tokens, DiagnosticList* diagnostics) {
    FileHeader header = { .allocator = allocator };
    header.modules.init(allocator);
    header.imports.init(allocator);
    Token[] all = tokens.tokens.array_view();
    for (usz i = 0; i < all.len; i++) {
        switch (all[i].kind) {
            case MODULE:
                usz end = i + 1;
                String? name = read_path(allocator, tokens, all, &end);
                if (try name) {
                    header.modules.push(name);
                } else {
                    SourceSpan span = tokens.span_of(all[i]);
                    c3slc::report_error(diagnostics, span, "'module' must be followed by a module name");
                }
                i = end - 1;
            case IMPORT:
                i = read_imports(
                    header:       &header,
                    tokens:       tokens,
                    all:          all,
                    import_index: i,
                    diagnostics:  diagnostics,
                );
            default:
                break;
        }
    }
    if (header.modules.is_empty()) {
        c3slc::report_error(diagnostics, { .source = tokens.source }, "the file has no 'module' declaration");
    }
    return header;
}

<* Free the names of a header.
   @param [&inout] header : "A header from read_header." *>
fn void destroy_header(FileHeader* header) {
    foreach (name : header.modules) name.free(header.allocator);
    foreach (&module_import : header.imports) module_import.name.free(header.allocator);
    header.modules.free();
    header.imports.free();
}

fn usz read_imports(FileHeader* header, TokenList* tokens, Token[] all, usz import_index, DiagnosticList* diagnostics) {
    usz i = import_index + 1;
    while (true) {
        usz start = i;
        String? name = read_path(header.allocator, tokens, all, &i);
        if (catch name) {
            SourceSpan span = tokens.span_of(all[import_index]);
            c3slc::report_error(diagnostics, span, "'import' must be followed by module names");
            return i;
        }
        Token first = all[start];
        Token last = all[i - 1];
        SourceSpan span = {
            .source = tokens.source,
            .offset = first.offset,
            .length = last.offset + last.length - first.offset,
        };
        header.imports.push({ .name = name, .span = span });
        while (i < all.len && (all[i].kind == AT_IDENT || all[i].kind == AT_TYPE_IDENT)) i++;
        if (i < all.len && all[i].kind == COMMA) {
            i++;
            continue;
        }
        return i;
    }
}

<* Read `name (:: name)*` at `*index`. On success `*index` is the first token after the path. *>
fn String? read_path(Allocator allocator, TokenList* tokens, Token[] all, usz* index) {
    usz i = *index;
    if (i >= all.len || all[i].kind != IDENT) return NOT_FOUND~;
    @pool() {
        DString path;
        path.init(tmem);
        path.append(tokens.text_of(all[i]));
        i++;
        while (i + 1 < all.len && all[i].kind == SCOPE && all[i + 1].kind == IDENT) {
            path.append("::");
            path.append(tokens.text_of(all[i + 1]));
            i += 2;
        }
        *index = i;
        return path.copy_str(allocator);
    };
}

fn void? index_directory(
    Allocator allocator,
    SourceMap* sources,
    List{IndexedFile}* index,
    String dir,
    PathSet* replaced,
) {
    @pool() {
        path::PathList entries = path::ls(tmem, path::tnew(dir)!, no_dirs: true, recursive: true)!;
        foreach (entry : entries) {
            String relative = ((String)entry).treplace("\\", "/");
            if (!relative.ends_with(".c3sl") && !relative.ends_with(".c3i")) continue;
            String full = string::tformat("%s/%s", dir, relative);
            if (replaced.has_key(normal_path(full))) continue;
            SourceId source = c3slc::load_source(sources, full)!;
            index.push({ .source = source, .modules = read_module_names(allocator, sources, source) });
        }
    };
}

fn List{String} read_module_names(Allocator allocator, SourceMap* sources, SourceId source) {
    DiagnosticList ignored = c3slc::create_diagnostic_list(allocator);
    defer c3slc::destroy_diagnostic_list(&ignored);
    TokenList tokens = syntax::lex_source(
        allocator:   allocator,
        sources:     sources,
        source:      source,
        diagnostics: &ignored,
    );
    defer syntax::destroy_token_list(&tokens);
    FileHeader header = read_header(allocator, &tokens, &ignored);
    List{String} modules = header.modules;
    header.modules = {};
    destroy_header(&header);
    return modules;
}

<* The absolute form of the path `text` in the temporary allocator, or `text` when it has none. *>
fn String normal_path(String text) {
    Path? full = path::tnew(text).absolute(tmem);
    if (try full) return (String)full;
    return text;
}

fn void add_paths(PathSet* set, SourceMap* sources, SourceId[] files) {
    foreach (file : files) set.set(normal_path(c3slc::source_file(sources, file).path), true);
}

<* The path of a file of `files` whose path an earlier file of `files` also has, or NOT_FOUND. The path belongs to
   the map. *>
fn String? duplicate_path(SourceMap* sources, SourceId[] files) {
    @pool() {
        PathSet seen;
        seen.tinit();
        foreach (file : files) {
            String path = c3slc::source_file(sources, file).path;
            String key = normal_path(path);
            if (seen.has_key(key)) return path;
            seen.set(key, true);
        }
    };
    return NOT_FOUND~;
}

fn bool add_module_files(List{IndexedFile}* index, String name, bool with_submodules, List{SourceId}* files) {
    bool found = false;
    foreach (&file : *index) {
        foreach (module_name : file.modules) {
            if (!module_matches(module_name, name, with_submodules)) continue;
            found = true;
            if (!contains(files, file.source)) files.push(file.source);
            break;
        }
    }
    return found;
}

fn bool module_matches(String module_name, String name, bool with_submodules) {
    if (module_name == name) return true;
    return with_submodules && module_name.len > name.len + 2
        && module_name.starts_with(name) && module_name[name.len:2] == "::";
}

fn bool contains(List{SourceId}* files, SourceId source) {
    foreach (file : *files) {
        if (file == source) return true;
    }
    return false;
}

fn bool is_standard_module(String name) => name == "std" || name.starts_with("std::");

fn void destroy_index(List{IndexedFile}* index) {
    foreach (&file : *index) {
        foreach (name : file.modules) name.free(index.allocator);
        file.modules.free();
    }
    index.free();
}
