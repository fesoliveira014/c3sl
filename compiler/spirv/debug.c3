module c3slc::spirv;
import std::collections::list;
import c3slc::check @public, c3slc::ir @public;

// The instructions of NonSemantic.Shader.DebugInfo.100, from extinst.nonsemantic.shader.debuginfo.100.grammar.json
// of the Vulkan SDK 1.4.357.0.
const uint DEBUG_INFO_NONE = 0;
const uint DEBUG_COMPILATION_UNIT = 1;
const uint DEBUG_TYPE_FUNCTION = 8;
const uint DEBUG_FUNCTION = 20;
const uint DEBUG_SCOPE = 23;
const uint DEBUG_SOURCE = 35;
const uint DEBUG_FUNCTION_DEFINITION = 101;
const uint DEBUG_SOURCE_CONTINUED = 102;
const uint DEBUG_LINE = 103;
const uint DEBUG_FLAG_IS_PUBLIC = 3;
const uint DEBUG_INFO_VERSION = 1;
const uint DEBUG_DWARF_VERSION = 4;

<* Start the debug information of a module whose source files are known: the extended instruction set and the
   compilation unit of the file of the entry point. The module has the form that `glslang -gVS` gives. *>
fn void Writer.start_debug_info(&self, uint entry) {
    self.add_extension("SPV_KHR_non_semantic_info");
    self.debug_set = self.new_id();
    self.debug_none = self.debug_inst(DEBUG_INFO_NONE, {});
    uint source = self.debug_source(self.program.functions[(sz)entry].name_span.source);
    self.debug_unit = self.debug_inst(DEBUG_COMPILATION_UNIT, {
        self.uint_constant(DEBUG_INFO_VERSION), self.uint_constant(DEBUG_DWARF_VERSION), source,
        self.uint_constant(SOURCE_LANGUAGE_UNKNOWN),
    });
}

<* An OpExtInst of the debug set in the global section, before every instruction of a function. *>
fn uint Writer.debug_inst(&self, uint instruction, uint[] operands) {
    uint id = self.new_id();
    self.emit_debug(&self.globals, id, instruction, operands);
    return id;
}

<* An OpExtInst of the debug set in the code of the current function. *>
fn void Writer.debug_code(&self, uint instruction, uint[] operands) {
    self.emit_debug(&self.code, self.new_id(), instruction, operands);
}

fn void Writer.emit_debug(&self, List{uint}* section, uint id, uint instruction, uint[] operands) {
    List{uint} words;
    words.tinit();
    words.push(self.type_id(check::VOID_TYPE));
    words.push(id);
    words.push(self.debug_set);
    words.push(instruction);
    foreach (word : operands) words.push(word);
    emit(section, OP_EXT_INST, words.array_view());
}

fn uint Writer.debug_string(&self, String text) {
    uint id = self.new_id();
    emit_with_string(section: &self.debug, op: OP_STRING, before: { id }, text: text);
    return id;
}

<* The DebugSource of the source file `source`: its path and its text, in pieces that fit in an OpString. *>
fn uint Writer.debug_source(&self, SourceId source) {
    if (self.debug_sources[(sz)source] != 0) return self.debug_sources[(sz)source];
    SourceFile* file = c3slc::source_file(self.sources, source);
    uint path = self.debug_string(file.path);
    String text = file.text;
    uint id = 0;
    while (id == 0 || text.len > 0) {
        sz end = text.len < MAX_SOURCE_CHUNK ? text.len : MAX_SOURCE_CHUNK;
        while (end < text.len && end > 0 && (text[end] & 0xc0) == 0x80) end--;
        uint piece = self.debug_string(text[:end]);
        if (id == 0) {
            id = self.debug_inst(DEBUG_SOURCE, { path, piece });
        } else {
            self.debug_inst(DEBUG_SOURCE_CONTINUED, { piece });
        }
        text = text[end..];
    }
    self.debug_sources[(sz)source] = id;
    return id;
}

<* The DebugFunction of `f`, at the name of its declaration. *>
fn uint Writer.debug_function_of(&self, ir::Function* f, bool entry) {
    List{uint} types;
    types.tinit();
    types.push(self.uint_constant(DEBUG_FLAG_IS_PUBLIC));
    types.push(entry ? self.type_id(check::VOID_TYPE) : self.debug_type(f.result));
    if (!entry) {
        foreach (&param : f.params) types.push(self.debug_type(param.type));
    }
    uint type = self.debug_inst(DEBUG_TYPE_FUNCTION, types.array_view());
    uint name = self.debug_string(f.name);
    SourcePosition position = c3slc::position_of(self.sources, f.name_span.source, f.name_span.offset);
    return self.debug_inst(DEBUG_FUNCTION, {
        name, type, self.debug_source(f.name_span.source), self.uint_constant(position.line),
        self.uint_constant(position.column), self.debug_unit, name, self.uint_constant(DEBUG_FLAG_IS_PUBLIC),
        self.uint_constant(position.line),
    });
}

<* The debug type of `type`. *>
fn uint Writer.debug_type(&self, TypeId type) {
    if (self.types.kind(self.flat(type)) == VOID) return self.type_id(check::VOID_TYPE);
    return self.debug_none;
}

<* Open the debug scope of the function in the first block, after its variables, and give the scope its
   OpFunction. *>
fn void Writer.define_debug_function(&self, uint function) {
    self.debug_code(DEBUG_SCOPE, { self.debug_function });
    self.debug_code(DEBUG_FUNCTION_DEFINITION, { self.debug_function, function });
    self.debug_scope_open = true;
}

<* A DebugLine for `span` when the module has debug information, the block is open, and the line or the column
   differs from the last DebugLine of the block. A block opens the scope of its function first, as each scope
   and each line ends at the end of a block. *>
fn void Writer.line(&self, SourceSpan span) {
    if (!self.sources || span.length == 0 || self.terminated) return;
    uint source = self.debug_source(span.source);
    SourcePosition position = c3slc::position_of(self.sources, span.source, span.offset);
    if (source == self.line_file && position.line == self.line_number && position.column == self.line_column) {
        return;
    }
    if (!self.debug_scope_open) {
        self.debug_code(DEBUG_SCOPE, { self.debug_function });
        self.debug_scope_open = true;
    }
    uint line = self.uint_constant(position.line);
    uint column = self.uint_constant(position.column);
    self.debug_code(DEBUG_LINE, { source, line, line, column, column });
    self.line_file = source;
    self.line_number = position.line;
    self.line_column = position.column;
}
