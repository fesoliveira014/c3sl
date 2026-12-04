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
  -g               Put the source files and the source line of each statement in the SPIR-V.
  --profile <name> The layout validation profile: 'scalar' (the default) or 'std430'.
  --check          Parse and check the input files and the files that they import. Write nothing.
  --list-modules   List the files that the input files import, directly or not.
  --dump-tokens    Write the tokens of each input file.
  --dump-tree      Write the syntax tree of each input file.
  --dump-ir        Check the input files and write the c3sl IR of their functions.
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
    c3slc::LayoutProfile profile;
    bool debug_lines;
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
    return run(&arguments);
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
            .inputs      = arguments.inputs.array_view(),
            .search_dirs = arguments.search_dirs.array_view(),
            .features    = arguments.features.array_view(),
        };
        failure = @catch(c3slc::find_modules(&compilation, &options));
        if (!failure) {
            if (arguments.mode == LIST_MODULES) {
                failure = @catch(c3slc::write_modules(&compilation, io::stdout()));
            } else {
                failure = @catch(c3slc::parse_modules(&compilation));
                if (!failure) failure = @catch(c3slc::check_modules(&compilation));
                if (!failure && arguments.mode == DUMP_IR) {
                    c3slc::lower_modules(&compilation);
                    failure = @catch(ir::write_module(&compilation.program, io::stdout()));
                }
                bool lowers = arguments.mode == COMPILE || (arguments.mode == CHECK && arguments.profile == STD430);
                if (!failure && lowers) {
                    c3slc::lower_modules(&compilation);
                    if (arguments.profile == STD430) failure = @catch(c3slc::check_std430_profile(&compilation));
                }
                if (!failure && arguments.mode == COMPILE) {
                    failure = @catch(c3slc::write_spirv(&compilation, arguments.output_dir, arguments.debug_lines));
                    if (!failure) failure = @catch(c3slc::write_bindings(&compilation, arguments.output_dir));
                }
            }
        }
    }
    (void)c3slc::write_diagnostics(io::stderr(), &compilation.sources, &compilation.diagnostics);
    if (failure) {
        switch (failure) {
            case c3slc::SOURCE_ERRORS:
                break;
            case c3slc::SOURCE_NOT_FOUND:
                io::eprintfn("c3slc: no file '%s'", compilation.failed_path);
            case c3slc::SEARCH_DIR_NOT_FOUND:
                io::eprintfn("c3slc: no directory '%s'", compilation.failed_path);
            default:
                if (compilation.failed_path) {
                    io::eprintfn("c3slc: cannot write '%s': %s", compilation.failed_path, failure);
                } else {
                    io::eprintfn("c3slc: %s", failure);
                }
        }
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}
