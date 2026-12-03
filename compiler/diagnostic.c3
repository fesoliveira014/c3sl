module c3slc;
import std::io, std::collections::list;

enum Severity {
    ERROR,
    WARNING,
    NOTE,
}

struct Diagnostic {
    Severity severity;
    SourceSpan span;
    String message;
}

struct DiagnosticList {
    Allocator allocator;
    List{Diagnostic} items;
    uint error_count;
}

<* Create an empty diagnostic list.
   Destroy it with destroy_diagnostic_list.
   @param allocator : "Allocator for the messages." *>
fn DiagnosticList create_diagnostic_list(Allocator allocator) {
    DiagnosticList list = { .allocator = allocator };
    list.items.init(allocator);
    return list;
}

<* Free every message of the list.
   @param [&inout] list : "A list from create_diagnostic_list." *>
fn void destroy_diagnostic_list(DiagnosticList* list) {
    foreach (&item : list.items) {
        item.message.free(list.allocator);
    }
    list.items.free();
}

<* Add a diagnostic with a formatted message.
   @param [&inout] list : "The list that receives the diagnostic."
   @param severity : "The severity of the diagnostic."
   @param span : "The source text that the diagnostic is about."
   @param format : "A format string for the message." *>
fn void report(DiagnosticList* list, Severity severity, SourceSpan span, String format, args...) @format(3) {
    String message = string::format(list.allocator, format, ...args);
    list.items.push({ .severity = severity, .span = span, .message = message });
    if (severity == ERROR) list.error_count++;
}

<* Add an error with a formatted message.
   @param [&inout] list : "The list that receives the error."
   @param span : "The source text that the error is about."
   @param format : "A format string for the message." *>
fn void report_error(DiagnosticList* list, SourceSpan span, String format, args...) @format(2) {
    report(list, ERROR, span, format, ...args);
}

<* Format one diagnostic as `path:line:column: severity: message`.
   @param allocator : "Allocator for the returned text."
   @param [&in] sources : "The map that holds the file of the diagnostic."
   @param [&in] diagnostic : "The diagnostic to format."
   @return "The formatted text, owned by the caller." *>
fn String format_diagnostic(Allocator allocator, SourceMap* sources, Diagnostic* diagnostic) {
    SourceFile* file = source_file(sources, diagnostic.span.source);
    SourcePosition position = position_of(sources, diagnostic.span.source, diagnostic.span.offset);
    return string::format(
        allocator,
        "%s:%d:%d: %s: %s",
        file.path,
        position.line,
        position.column,
        severity_name(diagnostic.severity),
        diagnostic.message,
    );
}

<* Write every diagnostic of a list, one on each line.
   @param out : "The stream that receives the text."
   @param [&in] sources : "The map that holds the files of the diagnostics."
   @param [&in] list : "The diagnostics to write."
   @return "Nothing, or the fault of the stream." *>
fn void? write_diagnostics(OutStream out, SourceMap* sources, DiagnosticList* list) {
    foreach (&item : list.items) {
        @pool() {
            io::fprintfn(out, "%s", format_diagnostic(tmem, sources, item))!;
        };
    }
}

fn String severity_name(Severity severity) @private {
    switch (severity) {
        case ERROR: return "error";
        case WARNING: return "warning";
        case NOTE: return "note";
    }
}
