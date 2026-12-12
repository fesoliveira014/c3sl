module c3slc;
import std::io, std::io::file, std::collections::list;
import c3slc::driver @public, c3slc::syntax @public, c3slc::check @public, c3slc::ir @public;
import c3slc::spirv;

const String VERSION = "0.7.4";

faultdef SEARCH_DIR_NOT_FOUND, SOURCE_ERRORS, UNKNOWN_SOURCE_KIND, DUPLICATE_SOURCE;

<* A source file in memory. `path` names it in the diagnostics, and its end gives its kind: `.c3sl`, `.c3i`, or
   `.c3`. The compiler copies the path and the text. *>
struct SourceText {
    String path;
    String text;
}

<* The inputs of a compilation. `inputs` are files on disk, and `texts` are input files in memory. An import finds
   the files of `search_dirs` and of `library`, which holds `.c3sl` and `.c3i` files in memory. A file in memory
   replaces a file of a search directory with the same path, and an input replaces a library file with the same
   path (architecture, section 9). Two inputs, or two library files, with the same path are an error. `profile`,
   `debug_lines`, and `no_optimize` are used by compile_shaders; the command line passes them to its own steps.
   `without_int64` asks for shaders that run without the device feature shaderInt64 (language, section 17.6).
   `no_optimize` turns the optimizer off, and so does `debug_lines` (architecture, section 5). `strict_access`
   rejects a resource that run-time data selects, when the code does not declare it with `@IndirectAccess`
   (language, section 7). *>
struct CompileOptions {
    String[] inputs;
    SourceText[] texts;
    String[] search_dirs;
    SourceText[] library;
    String[] features;
    LayoutProfile profile;
    bool debug_lines;
    bool without_int64;
    bool no_optimize;
    bool strict_access;
}

struct Compilation {
    Allocator allocator;
    SourceMap sources;
    DiagnosticList diagnostics;
    List{SourceId} files;
    List{SyntaxTree} trees;
    String[] features;
    bool without_int64;
    bool strict_access;
    Checker checker;
    bool has_checker;
    ir::Module program;
    bool has_program;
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
    if (compilation.has_program) ir::destroy_module(&compilation.program);
    if (compilation.has_checker) check::destroy_checker(&compilation.checker);
    foreach (&tree : compilation.trees) syntax::destroy_syntax_tree(tree);
    compilation.trees.free();
    compilation.files.free();
    destroy_diagnostic_list(&compilation.diagnostics);
    destroy_source_map(&compilation.sources);
}

<* Load the input files, on disk and in memory, and every .c3sl or .c3i file that they import, directly or not.
   On return, `compilation.files` holds the inputs first, then the imported files.
   When an input or a search directory is missing, or a path has no known kind, `compilation.failed_path` names it.
   The faults: SOURCE_NOT_FOUND for a missing input, SEARCH_DIR_NOT_FOUND for a missing search directory,
   UNKNOWN_SOURCE_KIND for an input that does not end in `.c3sl`, `.c3i`, or `.c3`, or a library file that does
   not end in `.c3sl` or `.c3i`, DUPLICATE_SOURCE for two inputs or two library files with the same path,
   SOURCE_ERRORS when a file has errors, or the fault of a file read.
   @param [&inout] compilation : "The compilation that receives the files and the diagnostics."
   @param [&in] options : "The inputs, the search directories, and the library files."
   @return "Nothing, or one of the faults above." *>
fn void? find_modules(Compilation* compilation, CompileOptions* options) {
    compilation.features = options.features;
    compilation.without_int64 = options.without_int64;
    compilation.strict_access = options.strict_access;
    foreach (input : options.inputs) {
        if (!is_input_kind(input)) {
            compilation.failed_path = input;
            return UNKNOWN_SOURCE_KIND~;
        }
        SourceId? source = load_source(&compilation.sources, input);
        if (catch err = source) {
            compilation.failed_path = input;
            return err~;
        }
        compilation.files.push(source);
    }
    foreach (&text : options.texts) {
        if (!is_input_kind(text.path)) {
            compilation.failed_path = text.path;
            return UNKNOWN_SOURCE_KIND~;
        }
        compilation.files.push(add_source(&compilation.sources, text.path, text.text, TEXT));
    }
    String? duplicate = driver::duplicate_path(&compilation.sources, compilation.files.array_view());
    if (try duplicate) {
        compilation.failed_path = duplicate;
        return DUPLICATE_SOURCE~;
    }
    return find_imports(compilation, options.search_dirs, options.library);
}

<* Load every .c3sl or .c3i file that the files of the compilation import, directly or not.
   When a search directory is missing, or a library file has no known kind, `compilation.failed_path` names it.
   @param [&inout] compilation : "A compilation that holds its input files."
   @param search_dirs : "The directories to search."
   @param library : "The .c3sl and .c3i files in memory to search."
   @return "Nothing, or a fault of find_modules other than SOURCE_NOT_FOUND." *>
fn void? find_imports(Compilation* compilation, String[] search_dirs, SourceText[] library = {}) {
    foreach (dir : search_dirs) {
        if (!file::is_dir(dir)) {
            compilation.failed_path = dir;
            return SEARCH_DIR_NOT_FOUND~;
        }
    }
    List{SourceId} library_files;
    library_files.init(compilation.allocator);
    defer library_files.free();
    foreach (&text : library) {
        if (!text.path.ends_with(".c3sl") && !text.path.ends_with(".c3i")) {
            compilation.failed_path = text.path;
            return UNKNOWN_SOURCE_KIND~;
        }
        library_files.push(add_source(&compilation.sources, text.path, text.text, LIBRARY));
    }
    String? duplicate = driver::duplicate_path(&compilation.sources, library_files.array_view());
    if (try duplicate) {
        compilation.failed_path = duplicate;
        return DUPLICATE_SOURCE~;
    }
    driver::collect_imports(
        allocator:   compilation.allocator,
        sources:     &compilation.sources,
        diagnostics: &compilation.diagnostics,
        search_dirs: search_dirs,
        library:     library_files.array_view(),
        files:       &compilation.files,
    )!;
    if (compilation.diagnostics.error_count > 0) return SOURCE_ERRORS~;
}

<* True for the path of an input: a `.c3sl` shader file, a `.c3i` interface file, or a shared `.c3` file. *>
fn bool is_input_kind(String path) => path.ends_with(".c3sl") || path.ends_with(".c3i") || path.ends_with(".c3");

<* Parse every file of the compilation. `compilation.trees` gets one tree for each file, in the same order.
   The parser reads function bodies in `.c3sl` files and in shared `.c3` files. A syntax error in a body of a
   `.c3` file is an error only when a shader calls the function.
   @param [&inout] compilation : "A compilation after find_modules."
   @return "Nothing; SOURCE_ERRORS when a file has syntax errors." *>
fn void? parse_modules(Compilation* compilation) {
    foreach (source : compilation.files) {
        String path = source_file(&compilation.sources, source).path;
        compilation.trees.push(syntax::parse_source(
            allocator:         compilation.allocator,
            sources:           &compilation.sources,
            source:            source,
            diagnostics:       &compilation.diagnostics,
            parse_bodies:      path.ends_with(".c3sl") || path.ends_with(".c3"),
            defer_body_errors: path.ends_with(".c3"),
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
        checker:       &compilation.checker,
        allocator:     compilation.allocator,
        sources:       &compilation.sources,
        diagnostics:   &compilation.diagnostics,
        trees:         compilation.trees.array_view(),
        features:      compilation.features,
        without_int64: compilation.without_int64,
    );
    compilation.has_checker = true;
    @pool() {
        compilation.checker.check_program();
    };
    if (compilation.diagnostics.error_count > 0) return SOURCE_ERRORS~;
}

<* Lower the checked functions to the c3sl IR. `compilation.program` holds the result. The lowering reports
   the errors that only show in the copy of a function for each pointer target, such as a read of a mesh output,
   and control flow that nests deeper than SPIR-V allows. Then the barrier check adds its warnings (language,
   section 17.4), and the access analysis finds the accesses of resources and memory. The access check reports
   an access that its access attributes do not allow (language, section 7).
   @param [&inout] compilation : "A compilation after check_modules, without errors."
   @return "Nothing; SOURCE_ERRORS when the lowering or the access check reports an error." *>
fn void? lower_modules(Compilation* compilation) {
    compilation.program = ir::lower_program(&compilation.checker, compilation.allocator);
    compilation.program.narrow_addresses = compilation.without_int64;
    compilation.has_program = true;
    ir::check_control_depth(&compilation.program, &compilation.diagnostics);
    if (compilation.diagnostics.error_count > 0) return SOURCE_ERRORS~;
    ir::check_barriers(&compilation.program, &compilation.diagnostics);
    ir::mark_uniform_indexes(&compilation.program);
    ir::infer_access(&compilation.program);
    ir::check_access(&compilation.program, &compilation.diagnostics, compilation.strict_access);
    if (compilation.diagnostics.error_count > 0) return SOURCE_ERRORS~;
}

<* Optimize the c3sl IR (architecture, section 5). Run it after every check, so the diagnostics, the resource
   bindings, and the layout checks describe the program as it is written. The device features come from the SPIR-V,
   so an optimized build can need fewer of them.
   @param [&inout] compilation : "A compilation after lower_modules and the profile check." *>
fn void optimize_modules(Compilation* compilation) {
    ir::optimize_module(&compilation.program);
}

<* Write one SPIR-V file for each entry point: `<module>.<entry>.spv` in `output_dir`, where `<module>` is the
   last part of the module name (architecture, section 8). When a write fails, `compilation.failed_path` names
   the file.
   @param [&inout] compilation : "A compilation after lower_modules."
   @param output_dir : "The directory for the files. It must exist."
   @param debug_lines : "Put the debug information of NonSemantic.Shader.DebugInfo.100 in the SPIR-V."
   @return "Nothing, or the fault of the file write." *>
fn void? write_spirv(Compilation* compilation, String output_dir, bool debug_lines = false) {
    foreach (index, &function : compilation.program.functions) {
        if (function.stage == NONE) continue;
        @pool() {
            String path = spirv_path(output_dir, function.module_name, function.name);
            SourceMap* sources = debug_lines ? &compilation.sources : null;
            uint[] words = spirv::write_entry_point(&compilation.program, (uint)index, sources);
            char[] bytes = ((char*)words.ptr)[:words.len * 4];
            if (catch err = file::save(path, bytes)) {
                compilation.failed_path = path.copy(compilation.allocator);
                return err~;
            }
        };
    }
}

<* The path of the SPIR-V file of the entry point `entry`, in the temporary allocator. *>
fn String spirv_path(String output_dir, String module_name, String entry) {
    return string::tformat("%s/%s.%s.spv", output_dir, short_module_name(module_name), entry);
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
    if (catch err = source) {
        compilation.failed_path = path;
        return err~;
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
    if (catch err = source) {
        compilation.failed_path = path;
        return err~;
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
