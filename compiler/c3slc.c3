module c3slc;
import std::io, std::io::file, std::collections::list;
import c3slc::driver @public, c3slc::syntax @public, c3slc::check @public, c3slc::ir @public;
import c3slc::spirv;

const String VERSION = "0.5.1";

faultdef SEARCH_DIR_NOT_FOUND, SOURCE_ERRORS;

<* The inputs of a compilation. `profile`, `debug_lines`, and `no_optimize` are used by compile_shaders; the
   command line passes them to its own steps. `without_int64` asks for shaders that run without the device
   feature shaderInt64 (language, section 17.6). `no_optimize` turns the optimizer off, and so does
   `debug_lines` (architecture, section 5). *>
struct CompileOptions {
    String[] inputs;
    String[] search_dirs;
    String[] features;
    LayoutProfile profile;
    bool debug_lines;
    bool without_int64;
    bool no_optimize;
}

struct Compilation {
    Allocator allocator;
    SourceMap sources;
    DiagnosticList diagnostics;
    List{SourceId} files;
    List{SyntaxTree} trees;
    String[] features;
    bool without_int64;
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

<* Load the input files and every .c3sl or .c3i file that they import, directly or not.
   On return, `compilation.files` holds the inputs first, then the imported files.
   When an input or a search directory is missing, `compilation.failed_path` names it.
   The faults: SOURCE_NOT_FOUND for a missing input, SEARCH_DIR_NOT_FOUND for a missing search directory,
   SOURCE_ERRORS when a file has errors, or the fault of a file read.
   @param [&inout] compilation : "The compilation that receives the files and the diagnostics."
   @param [&in] options : "The input files and the search directories."
   @return "Nothing, or one of the faults above." *>
fn void? find_modules(Compilation* compilation, CompileOptions* options) {
    compilation.features = options.features;
    compilation.without_int64 = options.without_int64;
    foreach (input : options.inputs) {
        SourceId? source = load_source(&compilation.sources, input);
        if (catch err = source) {
            compilation.failed_path = input;
            return err~;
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
   the errors that only show in the copy of a function for each pointer target, such as a read of a mesh output.
   Then the barrier check adds its warnings (language, section 17.4).
   @param [&inout] compilation : "A compilation after check_modules, without errors."
   @return "Nothing; SOURCE_ERRORS when the lowering reports an error." *>
fn void? lower_modules(Compilation* compilation) {
    compilation.program = ir::lower_program(&compilation.checker, compilation.allocator);
    compilation.program.narrow_addresses = compilation.without_int64;
    compilation.has_program = true;
    if (compilation.diagnostics.error_count > 0) return SOURCE_ERRORS~;
    ir::check_barriers(&compilation.program, &compilation.diagnostics);
    ir::mark_uniform_indexes(&compilation.program);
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
