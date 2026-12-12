module c3slc;
import std::io, std::collections::list;
import c3sl;
import c3slc::ir @public, c3slc::spirv;

<* One entry point of a CompiledShaders. `spirv` starts at a word boundary. *>
struct CompiledEntry {
    String module_name;
    ZString name;
    char[] spirv;
    c3sl::EntryReflection reflection;
}

<* A file that a compile used: an input, or a file that declares a module that the compile imported. *>
struct UsedSource {
    String path;
    SourceOrigin origin;
}

<* The files that compile_shaders used. Destroy it with destroy_used_sources. *>
struct UsedSources {
    Allocator allocator;
    List{UsedSource} files;
}

<* The entry points that compile_shaders compiled, in the order of the input files and then of the source. Destroy
   it with destroy_compiled_shaders. *>
struct CompiledShaders {
    Allocator allocator;
    List{CompiledEntry} entries;
}

struct CompileJob @private {
    Allocator allocator;
    CompileOptions* options;
    DString* messages;
    UsedSources* used;
    CompiledShaders result;
    fault failure;
}

<* Compile the input files of `options` in memory: the same steps as the command line, without files to write
   (architecture, section 9). Each entry point gets its SPIR-V and its reflection data, the values that the
   generated binding has. The texts in memory of `options` are borrowed for the call: the compiler copies them.
   Destroy a filled `used` with destroy_used_sources. The compile runs on its own thread with a large stack, and
   the call waits for it; a caller can call it from any thread (run_on_compile_thread).
   @param allocator : "Allocator for the result and for the work of the compiler."
   @param [&in] options : "The files on disk and in memory, the search directories, and the other choices."
   @param [&inout] messages : "Receives the diagnostics and the failure, as the command line writes them."
   @param used : "When not null, receives the files that the compile used, also when it fails."
   @return "The entry points; a fault of find_modules, SOURCE_ERRORS, or THREAD_NOT_STARTED." *>
fn CompiledShaders? compile_shaders(
    Allocator allocator,
    CompileOptions* options,
    DString* messages,
    UsedSources* used = null,
) {
    CompileJob job = { .allocator = allocator, .options = options, .messages = messages, .used = used };
    if (catch err = run_on_compile_thread(&run_compile_job, &job)) {
        (void)io::fprintfn(messages, "c3slc: the system could not start the thread that compiles");
        if (used) {
            *used = { .allocator = allocator };
            used.files.init(allocator);
        }
        return err~;
    }
    if (job.failure) return job.failure~;
    return job.result;
}

fn void run_compile_job(void* data) @private {
    CompileJob* job = data;
    CompiledShaders? result = compile_here(job.allocator, job.options, job.messages, job.used);
    if (catch err = result) {
        job.failure = err;
    } else {
        job.result = result;
    }
}

fn CompiledShaders? compile_here(
    Allocator allocator,
    CompileOptions* options,
    DString* messages,
    UsedSources* used,
) @private {
    Compilation compilation = create_compilation(allocator);
    defer destroy_compilation(&compilation);
    fault failure = @catch(compile_program(&compilation, options));
    if (used) *used = used_sources(&compilation, allocator);
    (void)write_diagnostics(messages, &compilation.sources, &compilation.diagnostics);
    if (failure) {
        (void)write_failure(messages, &compilation, failure);
        return failure~;
    }
    CompiledShaders shaders = { .allocator = allocator };
    shaders.entries.init(allocator);
    SourceMap* sources = options.debug_lines ? &compilation.sources : null;
    foreach (index, &function : compilation.program.functions) {
        if (function.stage == NONE) continue;
        @pool() {
            uint[] words = spirv::write_entry_point(&compilation.program, (uint)index, sources);
            String bytes = (String)((char*)words.ptr)[:words.len * uint::size];
            shaders.entries.push({
                .module_name = function.module_name.copy(allocator),
                .name        = function.name.zstr_copy(allocator),
                .spirv       = bytes.copy(allocator),
                .reflection  = entry_reflection(&compilation, (uint)index, allocator),
            });
        };
    }
    return shaders;
}

<* Free everything that a UsedSources holds.
   @param [&inout] used : "A UsedSources that compile_shaders filled." *>
fn void destroy_used_sources(UsedSources* used) {
    foreach (&file : used.files) file.path.free(used.allocator);
    used.files.free();
}

fn UsedSources used_sources(Compilation* compilation, Allocator allocator) @private {
    UsedSources used = { .allocator = allocator };
    used.files.init(allocator);
    foreach (source : compilation.files) {
        SourceFile* file = source_file(&compilation.sources, source);
        used.files.push({ .path = file.path.copy(allocator), .origin = file.origin });
    }
    return used;
}

<* Free everything that a CompiledShaders holds.
   @param [&inout] shaders : "A result of compile_shaders." *>
fn void destroy_compiled_shaders(CompiledShaders* shaders) {
    foreach (&entry : shaders.entries) {
        alloc::free(shaders.allocator, entry.module_name.ptr);
        alloc::free(shaders.allocator, entry.name);
        alloc::free(shaders.allocator, entry.spirv.ptr);
        alloc::free(shaders.allocator, entry.reflection.bindings.ptr);
        alloc::free(shaders.allocator, entry.reflection.push_pointers.ptr);
        free_usages(entry.reflection.resources, shaders.allocator);
    }
    shaders.entries.free();
}

<* The entry point `name` of `shaders`, or null when it has none. When two modules have an entry point with this
   name, the first one. *>
fn CompiledEntry* CompiledShaders.entry(&self, String name) {
    foreach (&entry : self.entries) {
        if (entry.name.str_view() == name) return entry;
    }
    return null;
}

<* Find, parse, check, and lower the files of `options`, and check the layout profile.
   @return "Nothing, or one of the faults of compile_shaders." *>
fn void? compile_program(Compilation* compilation, CompileOptions* options) {
    find_modules(compilation, options)!;
    parse_modules(compilation)!;
    check_modules(compilation)!;
    lower_modules(compilation)!;
    if (options.profile == STD430) check_std430_profile(compilation)!;
    if (!options.no_optimize && !options.debug_lines) optimize_modules(compilation);
}

<* Write the text that explains `failure`. SOURCE_ERRORS has no text: the diagnostics explain it.
   @param out : "The stream that receives the text."
   @param [&in] compilation : "The compilation that failed."
   @param failure : "The fault of the compilation."
   @return "Nothing, or the fault of the stream." *>
fn void? write_failure(OutStream out, Compilation* compilation, fault failure) {
    switch (failure) {
        case SOURCE_ERRORS:
            break;
        case SOURCE_NOT_FOUND:
            io::fprintfn(out, "c3slc: no file '%s'", compilation.failed_path)!;
        case SEARCH_DIR_NOT_FOUND:
            io::fprintfn(out, "c3slc: no directory '%s'", compilation.failed_path)!;
        case DUPLICATE_SOURCE:
            io::fprintfn(out, "c3slc: two sources have the path '%s'", compilation.failed_path)!;
        case UNKNOWN_SOURCE_KIND:
            io::fprintfn(
                out,
                "c3slc: '%s' is not a source file: an input ends in .c3sl, .c3i, or .c3, "
                    +++ "a library file in .c3sl or .c3i",
                compilation.failed_path,
            )!;
        default:
            if (compilation.failed_path) {
                io::fprintfn(out, "c3slc: cannot write '%s': %s", compilation.failed_path, failure)!;
            } else {
                io::fprintfn(out, "c3slc: %s", failure)!;
            }
    }
}
