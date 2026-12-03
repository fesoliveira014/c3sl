module c3slc;
import std::io, std::io::file, std::collections::list;
import c3slc::driver @public, c3slc::syntax @public, c3slc::check @public;

const String VERSION = "0.1.0";

faultdef SEARCH_DIR_NOT_FOUND, SOURCE_ERRORS;

struct CompileOptions {
    String[] inputs;
    String[] search_dirs;
}

struct Compilation {
    Allocator allocator;
    SourceMap sources;
    DiagnosticList diagnostics;
    List{SourceId} files;
    List{SyntaxTree} trees;
    Checker checker;
    bool has_checker;
    String failed_path;
}

<* Create an empty compilation.
   Destroy it with destroy_compilation.
   @param allocator : "Allocator for the source texts, the diagnostics, and the file list." *>
fn Compilation create_compilation(Allocator allocator) {
    Compilation compilation = {
        .allocator   = allocator,
        .sources     = create_source_map(allocator),
        .diagnostics = create_diagnostic_list(allocator),
    };
    compilation.files.init(allocator);
    compilation.trees.init(allocator);
    return compilation;
}

<* Free everything that a compilation holds.
   @param [&inout] compilation : "A compilation from create_compilation." *>
fn void destroy_compilation(Compilation* compilation) {
    if (compilation.has_checker) check::destroy_checker(&compilation.checker);
    foreach (&tree : compilation.trees) syntax::destroy_syntax_tree(tree);
    compilation.trees.free();
    compilation.files.free();
    destroy_diagnostic_list(&compilation.diagnostics);
    destroy_source_map(&compilation.sources);
}

<* Load the input files and every .c3sl or .c3i file that they import, directly or not.
   On return, `compilation.files` holds the inputs first, then the imported files.
   When an input or a search directory is missing, `compilation.failed_path` names it.
   The faults: SOURCE_NOT_FOUND for a missing input, SEARCH_DIR_NOT_FOUND for a missing search directory,
   SOURCE_ERRORS when a file has errors, or the fault of a file read.
   @param [&inout] compilation : "The compilation that receives the files and the diagnostics."
   @param [&in] options : "The input files and the search directories."
   @return "Nothing, or one of the faults above." *>
fn void? find_modules(Compilation* compilation, CompileOptions* options) {
    foreach (input : options.inputs) {
        SourceId? source = load_source(&compilation.sources, input);
        if (catch excuse = source) {
            compilation.failed_path = input;
            return excuse~;
        }
        compilation.files.push(source);
    }
    return find_imports(compilation, options.search_dirs);
}

<* Load every .c3sl or .c3i file that the files of the compilation import, directly or not.
   When a search directory is missing, `compilation.failed_path` names it.
   @param [&inout] compilation : "A compilation that holds its input files."
   @param search_dirs : "The directories to search."
   @return "Nothing; SEARCH_DIR_NOT_FOUND, SOURCE_ERRORS, or the fault of a file read." *>
fn void? find_imports(Compilation* compilation, String[] search_dirs) {
    foreach (dir : search_dirs) {
        if (!file::is_dir(dir)) {
            compilation.failed_path = dir;
            return SEARCH_DIR_NOT_FOUND~;
        }
    }
    driver::collect_imports(
        allocator:   compilation.allocator,
        sources:     &compilation.sources,
        diagnostics: &compilation.diagnostics,
        search_dirs: search_dirs,
        files:       &compilation.files,
    )!;
    if (compilation.diagnostics.error_count > 0) return SOURCE_ERRORS~;
}

<* Parse every file of the compilation. `compilation.trees` gets one tree for each file, in the same order.
   The parser reads function bodies only in `.c3sl` files. A body in a `.c3` file is parsed when a shader
   calls the function.
   @param [&inout] compilation : "A compilation after find_modules."
   @return "Nothing; SOURCE_ERRORS when a file has syntax errors." *>
fn void? parse_modules(Compilation* compilation) {
    foreach (source : compilation.files) {
        String path = source_file(&compilation.sources, source).path;
        compilation.trees.push(syntax::parse_source(
            allocator:    compilation.allocator,
            sources:      &compilation.sources,
            source:       source,
            diagnostics:  &compilation.diagnostics,
            parse_bodies: path.ends_with(".c3sl"),
        ));
    }
    if (compilation.diagnostics.error_count > 0) return SOURCE_ERRORS~;
}

<* Check the parsed files: resolve names, check types, compute layouts, and check each entry point.
   `compilation.checker` holds the result.
   @param [&inout] compilation : "A compilation after parse_modules."
   @return "Nothing; SOURCE_ERRORS when the checker reports an error." *>
fn void? check_modules(Compilation* compilation) {
    check::init_checker(
        checker:     &compilation.checker,
        allocator:   compilation.allocator,
        sources:     &compilation.sources,
        diagnostics: &compilation.diagnostics,
        trees:       compilation.trees.array_view(),
    );
    compilation.has_checker = true;
    @pool() {
        compilation.checker.check_program();
    };
    if (compilation.diagnostics.error_count > 0) return SOURCE_ERRORS~;
}

<* Write one line for each file of the compilation: its module names, then its path.
   @param [&in] compilation : "A compilation after find_modules."
   @param out : "The stream that receives the text."
   @return "Nothing, or the fault of the stream." *>
fn void? write_modules(Compilation* compilation, OutStream out) {
    foreach (source : compilation.files) {
        @pool() {
            DiagnosticList ignored = create_diagnostic_list(tmem);
            TokenList tokens = syntax::lex_source(
                allocator:   tmem,
                sources:     &compilation.sources,
                source:      source,
                diagnostics: &ignored,
            );
            driver::FileHeader header = driver::read_header(tmem, &tokens, &ignored);
            DString names;
            names.init(tmem);
            foreach (index, name : header.modules) {
                if (index > 0) names.append(", ");
                names.append(name);
            }
            io::fprintfn(out, "%s %s", names.str_view(), source_file(&compilation.sources, source).path)!;
        };
    }
}

<* Load one file and write its tokens, one on each line: `line:column KIND text`.
   @param [&inout] compilation : "The compilation that receives the file and its lexical errors."
   @param path : "Path of the file."
   @param out : "The stream that receives the text."
   @return "Nothing; SOURCE_ERRORS when the file has lexical errors, or the fault of the file read or of the stream." *>
fn void? write_tokens(Compilation* compilation, String path, OutStream out) {
    SourceId? source = load_source(&compilation.sources, path);
    if (catch excuse = source) {
        compilation.failed_path = path;
        return excuse~;
    }
    @pool() {
        TokenList tokens = syntax::lex_source(
            allocator:   tmem,
            sources:     &compilation.sources,
            source:      source,
            diagnostics: &compilation.diagnostics,
        );
        foreach (token : tokens.tokens) {
            SourcePosition position = position_of(&compilation.sources, source, token.offset);
            io::fprintfn(out, "%d:%d %s %s", position.line, position.column, token.kind, tokens.text_of(token))!;
        }
    };
    if (compilation.diagnostics.error_count > 0) return SOURCE_ERRORS~;
}

<* Load one file, parse it, and write its syntax tree: one line for each module section, import, and declaration.
   The parser reads function bodies only in a `.c3sl` file.
   @param [&inout] compilation : "The compilation that receives the file and its syntax errors."
   @param path : "Path of the file."
   @param out : "The stream that receives the text."
   @return "Nothing; SOURCE_ERRORS when the file has errors, or the fault of the file read or of the stream." *>
fn void? write_tree(Compilation* compilation, String path, OutStream out) {
    SourceId? source = load_source(&compilation.sources, path);
    if (catch excuse = source) {
        compilation.failed_path = path;
        return excuse~;
    }
    @pool() {
        SyntaxTree tree = syntax::parse_source(
            allocator:    tmem,
            sources:      &compilation.sources,
            source:       source,
            diagnostics:  &compilation.diagnostics,
            parse_bodies: path.ends_with(".c3sl"),
        );
        DString text;
        text.init(tmem);
        tree.print_tree(&text);
        io::fprint(out, text.str_view())!;
    };
    if (compilation.diagnostics.error_count > 0) return SOURCE_ERRORS~;
}
