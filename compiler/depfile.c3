module c3slc;
import std::io::file, std::collections::list;

<* Write the dependency file of a compilation to `path`, for a build program that reads the Make format. When the
   write fails, `compilation.failed_path` names the file.
   @param [&inout] compilation : "A compilation after lower_modules."
   @param output_dir : "The directory that write_spirv and write_bindings write to."
   @param path : "Path of the dependency file."
   @return "Nothing, or the fault of the file write." *>
fn void? write_depfile(Compilation* compilation, String output_dir, String path) {
    @pool() {
        if (catch err = file::save(path, depfile_text(compilation, output_dir))) {
            compilation.failed_path = path;
            return err~;
        }
    };
}

<* One Make rule, in the temporary allocator: the targets are the bindings and then the SPIR-V files, and the
   dependencies are all files of the compilation. The text is empty when the program has no entry point.
   @param [&in] compilation : "A compilation after lower_modules."
   @param output_dir : "The directory of the output files." *>
fn String depfile_text(Compilation* compilation, String output_dir) {
    List{String} targets;
    targets.tinit();
    foreach (&function : compilation.program.functions) {
        if (function.stage == NONE) continue;
        String binding = binding_path(output_dir, function.module_name);
        if (!array::contains(targets.array_view(), binding)) targets.push(binding);
    }
    if (targets.is_empty()) return "";
    foreach (&function : compilation.program.functions) {
        if (function.stage == NONE) continue;
        targets.push(spirv_path(output_dir, function.module_name, function.name));
    }
    DString text;
    text.tinit();
    foreach (index, target : targets) {
        if (index > 0) text.append(" ");
        append_make_path(&text, target);
    }
    text.append(":");
    foreach (source : compilation.files) {
        text.append(" \\\n  ");
        append_make_path(&text, source_file(&compilation.sources, source).path);
    }
    text.append("\n");
    return text.str_view();
}

<* Append `path` with the escapes of GNU Make. A Windows path gets `/`, because Make can read `\` as an escape. *>
fn void append_make_path(DString* text, String path) @private {
    foreach (c : path) {
        switch (c) {
            case ' ': text.append("\\ ");
            case '#': text.append("\\#");
            case '$': text.append("$$");
            case '\\': text.append(env::WIN32 ? "/" : "\\");
            default: text.append_char(c);
        }
    }
}
