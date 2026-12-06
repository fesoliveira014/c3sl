module c3slc::spirv;
import std::collections::list;
import c3slc::check @public, c3slc::ir @public;

// The instructions of NonSemantic.Shader.DebugInfo.100, from extinst.nonsemantic.shader.debuginfo.100.grammar.json
// of the Vulkan SDK 1.4.357.0.
const uint DEBUG_INFO_NONE = 0;
const uint DEBUG_COMPILATION_UNIT = 1;
const uint DEBUG_TYPE_BASIC = 2;
const uint DEBUG_TYPE_ARRAY = 5;
const uint DEBUG_TYPE_VECTOR = 6;
const uint DEBUG_TYPE_FUNCTION = 8;
const uint DEBUG_TYPE_COMPOSITE = 10;
const uint DEBUG_TYPE_MEMBER = 11;
const uint DEBUG_FUNCTION = 20;
const uint DEBUG_SCOPE = 23;
const uint DEBUG_LOCAL_VARIABLE = 26;
const uint DEBUG_DECLARE = 28;
const uint DEBUG_EXPRESSION = 31;
const uint DEBUG_SOURCE = 35;
const uint DEBUG_FUNCTION_DEFINITION = 101;
const uint DEBUG_SOURCE_CONTINUED = 102;
const uint DEBUG_LINE = 103;
const uint DEBUG_TYPE_MATRIX = 108;
const uint DEBUG_FLAG_IS_PUBLIC = 3;
const uint DEBUG_FLAG_IS_LOCAL = 4;
const uint DEBUG_ENCODING_BOOLEAN = 2;
const uint DEBUG_ENCODING_FLOAT = 3;
const uint DEBUG_ENCODING_SIGNED = 4;
const uint DEBUG_ENCODING_UNSIGNED = 6;
const uint DEBUG_TAG_STRUCTURE = 1;

struct DebugType {
    TypeId type;
    uint id;
}
const uint DEBUG_INFO_VERSION = 1;
const uint DEBUG_DWARF_VERSION = 4;

<* Start the debug information of a module whose source files are known: the extended instruction set and the
   compilation unit of the file of the entry point. The module has the form that `glslang -gVS` gives. *>
fn void Writer.start_debug_info(&self, uint entry) {
    self.add_extension("SPV_KHR_non_semantic_info");
    self.debug_set = self.new_id();
    self.debug_none = self.debug_inst(DEBUG_INFO_NONE, {});
    self.debug_expression = self.debug_inst(DEBUG_EXPRESSION, {});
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

<* The debug type of `type`, made one time: a number, a vector, a matrix, an array, or a struct of them. Other
   types, such as resources and pointers, have DebugInfoNone. As in `glslang -gVS`, the sizes and the offsets
   of struct members are 0. *>
fn uint Writer.debug_type(&self, TypeId type) {
    type = self.flat(type);
    foreach (entry : self.debug_types) {
        if (entry.type == type) return entry.id;
    }
    TypeInfo info = *self.types.get(type);
    uint id;
    switch (info.kind) {
        case VOID:
            return self.type_id(check::VOID_TYPE);
        case BOOL:
            id = self.debug_basic(info.name, 32, DEBUG_ENCODING_BOOLEAN);
        case INTEGER:
            uint encoding = info.is_signed ? DEBUG_ENCODING_SIGNED : DEBUG_ENCODING_UNSIGNED;
            id = self.debug_basic(info.name, info.size * 8, encoding);
        case FLOAT:
            id = self.debug_basic(info.name, info.size * 8, DEBUG_ENCODING_FLOAT);
        case VECTOR:
            uint element = self.debug_type(info.element);
            if (element == self.debug_none) return element;
            id = self.debug_inst(DEBUG_TYPE_VECTOR, { element, self.uint_constant(info.length) });
        case MATRIX:
            uint column = self.debug_type(info.element);
            if (column == self.debug_none) return column;
            uint column_major = self.constant_id(check::BOOL_TYPE, check::bool_value(true));
            id = self.debug_inst(DEBUG_TYPE_MATRIX, { column, self.uint_constant(info.length), column_major });
        case ARRAY:
            uint element = self.debug_type(info.element);
            if (element == self.debug_none) return element;
            id = self.debug_inst(DEBUG_TYPE_ARRAY, { element, self.uint_constant(info.length) });
        case STRUCT:
            id = self.debug_struct(type, info);
        default:
            return self.debug_none;
    }
    if (id != self.debug_none) self.debug_types.push({ type, id });
    return id;
}

fn uint Writer.debug_basic(&self, String name, uint bits, uint encoding) {
    return self.debug_inst(DEBUG_TYPE_BASIC, {
        self.debug_string(name), self.uint_constant(bits), self.uint_constant(encoding), self.uint_constant(0) });
}

<* A DebugTypeComposite at the first member of the struct, with a DebugTypeMember for each member. A struct
   with a member that has no debug type has DebugInfoNone. *>
fn uint Writer.debug_struct(&self, TypeId type, TypeInfo info) {
    MemberInfo[] members = self.types.members_of(type);
    if (members.len == 0 || members[0].span.length == 0) return self.debug_none;
    List{uint} operands;
    operands.tinit();
    uint zero = self.uint_constant(0);
    uint flags = self.uint_constant(DEBUG_FLAG_IS_PUBLIC);
    List{uint} member_ids;
    member_ids.tinit();
    foreach (member : members) {
        uint member_type = self.debug_type(member.type);
        if (member_type == self.debug_none || member.span.length == 0) return self.debug_none;
        SourcePosition position = c3slc::position_of(self.sources, member.span.source, member.span.offset);
        member_ids.push(self.debug_inst(DEBUG_TYPE_MEMBER, {
            self.debug_string(member.name), member_type, self.debug_source(member.span.source),
            self.uint_constant(position.line), self.uint_constant(position.column), zero, zero, flags,
        }));
    }
    SourceSpan first = members[0].span;
    SourcePosition position = c3slc::position_of(self.sources, first.source, first.offset);
    uint name = self.debug_string(info.name);
    operands.push_all({
        name, self.uint_constant(DEBUG_TAG_STRUCTURE), self.debug_source(first.source),
        self.uint_constant(position.line), self.uint_constant(position.column), self.debug_unit, name, zero, flags,
    });
    foreach (member : member_ids) operands.push(member);
    return self.debug_inst(DEBUG_TYPE_COMPOSITE, operands.array_view());
}

<* Open the debug scope of the function in the first block, after its variables, give the scope its
   OpFunction, and declare each named local variable that has a debug type with a DebugDeclare of its
   OpVariable. *>
fn void Writer.define_debug_function(&self, uint function) {
    self.debug_code(DEBUG_SCOPE, { self.debug_function });
    self.debug_code(DEBUG_FUNCTION_DEFINITION, { self.debug_function, function });
    self.debug_scope_open = true;
    foreach (index, &slot : self.function.slots) {
        uint variable = self.slot_variables[index];
        if (variable == 0 || slot.span.length == 0 || slot.name.len == 0) continue;
        uint type = self.debug_type(slot.type);
        if (type == self.debug_none) continue;
        SourcePosition position = c3slc::position_of(self.sources, slot.span.source, slot.span.offset);
        uint local = self.debug_inst(DEBUG_LOCAL_VARIABLE, {
            self.debug_string(slot.name), type, self.debug_source(slot.span.source), self.uint_constant(position.line),
            self.uint_constant(position.column), self.debug_function, self.uint_constant(DEBUG_FLAG_IS_LOCAL),
        });
        self.debug_code(DEBUG_DECLARE, { local, variable, self.debug_expression });
    }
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
