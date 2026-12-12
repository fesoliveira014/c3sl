module c3slc::cli;
import std::io, std::collections::list;
import c3slc, c3slc::ir;

const int EXIT_SUCCESS = 0;
const int EXIT_FAILURE = 1;
const int EXIT_USAGE = 2;

const String USAGE = `usage: c3slc [options] <file>...

Each <file> is a shader file (.c3sl), or a shared file (.c3) with functions that the shaders can call.

Options:
  -o <dir>         Write the output files to <dir>. The default is the current directory.
  -I <dir>         Search <dir> and its subdirectories for imported modules.
  -D <name>        Define the feature flag <name> for '@feat' and '$feat', as 'c3c -D' does.
  -g               Put debug information (NonSemantic.Shader.DebugInfo.100) in the SPIR-V. It turns the
                   optimizer off.
  -O0              Do not optimize the c3sl IR.
  --profile <name> The layout validation profile: 'scalar' (the default) or 'std430'.
  --strict-access  Reject a resource that run-time data selects, unless the binding or a member that selects it
                   has '@IndirectAccess'.
  --without <name> Write shaders that run without the device feature <name>. Only 'shaderInt64' is
                   supported.
  --depfile <file> Write <file>, a Make rule that lists the output files and the files that they come from.
  --check          Parse and check the input files and the files that they import. Write nothing.
  --list-modules   List the files that the input files import, directly or not.
  --dump-tokens    Write the tokens of each input file.
  --dump-tree      Write the syntax tree of each input file.
  --dump-ir        Check the input files and write the c3sl IR of their functions, after the optimizer.
  --version        Write the version and stop.
  -h, --help       Write this text and stop.`;

enum Mode {
    COMPILE,
    CHECK,
    LIST_MODULES,
    DUMP_TOKENS,
    DUMP_TREE,
    DUMP_IR,
    VERSION,
    HELP,
}

struct Arguments {
    Mode mode;
    List{String} inputs;
    List{String} search_dirs;
    List{String} features;
    String output_dir;
    String depfile;
    c3slc::LayoutProfile profile;
    bool debug_lines;
    bool without_int64;
    bool no_optimize;
    bool strict_access;
}

struct CliJob {
    Arguments* arguments;
    int exit_code;
}

faultdef INVALID_ARGUMENTS;

fn int main(String[] args) {
    Arguments arguments = { .output_dir = "." };
    arguments.inputs.init(mem);
    arguments.search_dirs.init(mem);
    arguments.features.init(mem);
    defer {
        arguments.inputs.free();
        arguments.search_dirs.free();
        arguments.features.free();
    }
    if (catch parse_arguments(args[1..], &arguments)) {
        io::eprintfn("%s", USAGE);
        return EXIT_USAGE;
    }
    switch (arguments.mode) {
        case VERSION:
            io::printfn("c3slc %s", c3slc::VERSION);
            return EXIT_SUCCESS;
        case HELP:
            io::printfn("%s", USAGE);
            return EXIT_SUCCESS;
        default:
            break;
    }
    if (arguments.inputs.is_empty()) {
        io::eprintfn("c3slc: no input files");
        io::eprintfn("%s", USAGE);
        return EXIT_USAGE;
    }
    if (arguments.depfile && arguments.mode != COMPILE) {
        io::eprintfn("c3slc: '--depfile' is only for a run that writes the output files");
        return EXIT_USAGE;
    }
    CliJob job = { .arguments = &arguments };
    if (catch c3slc::run_on_compile_thread(&run_job, &job)) {
        io::eprintfn("c3slc: the system could not start the thread that compiles");
        return EXIT_FAILURE;
    }
    return job.exit_code;
}

fn void run_job(void* data) {
    CliJob* job = data;
    job.exit_code = run(job.arguments);
}

fn void? parse_arguments(String[] args, Arguments* arguments) {
    for (usz i = 0; i < args.len; i++) {
        String arg = args[i];
        switch {
            case arg == "-o":
                if (i + 1 >= args.len) {
                    io::eprintfn("c3slc: '-o' must be followed by a directory");
                    return INVALID_ARGUMENTS~;
                }
                arguments.output_dir = args[++i];
            case arg == "--depfile":
                if (i + 1 >= args.len) {
                    io::eprintfn("c3slc: '--depfile' must be followed by a file");
                    return INVALID_ARGUMENTS~;
                }
                arguments.depfile = args[++i];
            case arg == "-I":
                if (i + 1 >= args.len) {
                    io::eprintfn("c3slc: '-I' must be followed by a directory");
                    return INVALID_ARGUMENTS~;
                }
                arguments.search_dirs.push(args[++i]);
            case arg.starts_with("-I"):
                arguments.search_dirs.push(arg[2..]);
            case arg == "-D":
                if (i + 1 >= args.len) {
                    io::eprintfn("c3slc: '-D' must be followed by a feature flag");
                    return INVALID_ARGUMENTS~;
                }
                arguments.features.push(args[++i]);
            case arg.starts_with("-D"):
                arguments.features.push(arg[2..]);
            case arg == "--without":
                String name = i + 1 < args.len ? args[++i] : "";
                if (name != "shaderInt64") {
                    io::eprintfn("c3slc: '--without' must be followed by 'shaderInt64', the only feature that c3slc "
                        "can leave out");
                    return INVALID_ARGUMENTS~;
                }
                arguments.without_int64 = true;
            case arg == "--profile":
                String name = i + 1 < args.len ? args[++i] : "";
                switch (name) {
                    case "scalar": arguments.profile = SCALAR;
                    case "std430": arguments.profile = STD430;
                    default:
                        io::eprintfn("c3slc: '--profile' must be followed by 'scalar' or 'std430'");
                        return INVALID_ARGUMENTS~;
                }
            case arg == "-g":
                arguments.debug_lines = true;
            case arg == "-O0":
                arguments.no_optimize = true;
            case arg == "--strict-access":
                arguments.strict_access = true;
            case arg == "--check":
                arguments.mode = CHECK;
            case arg == "--list-modules":
                arguments.mode = LIST_MODULES;
            case arg == "--dump-tokens":
                arguments.mode = DUMP_TOKENS;
            case arg == "--dump-tree":
                arguments.mode = DUMP_TREE;
            case arg == "--dump-ir":
                arguments.mode = DUMP_IR;
            case arg == "--version":
                arguments.mode = VERSION;
            case arg == "-h" || arg == "--help":
                arguments.mode = HELP;
            case arg.starts_with("-"):
                io::eprintfn("c3slc: unknown option '%s'", arg);
                return INVALID_ARGUMENTS~;
            default:
                arguments.inputs.push(arg);
        }
    }
}

fn int run(Arguments* arguments) {
    Compilation compilation = c3slc::create_compilation(mem);
    defer c3slc::destroy_compilation(&compilation);
    fault failure;
    if (arguments.mode == DUMP_TOKENS || arguments.mode == DUMP_TREE) {
        foreach (input : arguments.inputs) {
            if (arguments.mode == DUMP_TOKENS) {
                failure = @catch(c3slc::write_tokens(&compilation, input, io::stdout()));
            } else {
                failure = @catch(c3slc::write_tree(&compilation, input, io::stdout()));
            }
            if (failure) break;
        }
    } else {
        CompileOptions options = {
            .inputs        = arguments.inputs.array_view(),
            .search_dirs   = arguments.search_dirs.array_view(),
            .features      = arguments.features.array_view(),
            .profile       = arguments.profile,
            .debug_lines   = arguments.debug_lines,
            .without_int64 = arguments.without_int64,
            .no_optimize   = arguments.no_optimize,
            .strict_access = arguments.strict_access,
        };
        failure = @catch(c3slc::find_modules(&compilation, &options));
        if (!failure) {
            if (arguments.mode == LIST_MODULES) {
                failure = @catch(c3slc::write_modules(&compilation, io::stdout()));
            } else {
                failure = @catch(c3slc::parse_modules(&compilation));
                if (!failure) failure = @catch(c3slc::check_modules(&compilation));
                if (!failure) failure = @catch(c3slc::lower_modules(&compilation));
                if (!failure && arguments.mode != DUMP_IR && options.profile == STD430) {
                    failure = @catch(c3slc::check_std430_profile(&compilation));
                }
                bool writes = arguments.mode == COMPILE || arguments.mode == DUMP_IR;
                if (!failure && writes && !options.no_optimize && !options.debug_lines) {
                    c3slc::optimize_modules(&compilation);
                }
                if (!failure && arguments.mode == DUMP_IR) {
                    failure = @catch(ir::write_module(&compilation.program, io::stdout()));
                }
                if (!failure && arguments.mode == COMPILE) {
                    failure = @catch(c3slc::write_spirv(&compilation, arguments.output_dir, options.debug_lines));
                    if (!failure) failure = @catch(c3slc::write_bindings(&compilation, arguments.output_dir));
                    if (!failure && arguments.depfile) {
                        failure = @catch(c3slc::write_depfile(&compilation, arguments.output_dir, arguments.depfile));
                    }
                }
            }
        }
    }
    (void)c3slc::write_diagnostics(io::stderr(), &compilation.sources, &compilation.diagnostics);
    if (failure) {
        (void)c3slc::write_failure(io::stderr(), &compilation, failure);
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}
