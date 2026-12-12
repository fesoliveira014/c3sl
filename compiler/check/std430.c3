module c3slc::check;
import c3slc;

<* Why a layout does not pass the std430 or the std140 rules, and where. An empty `message` means that it
   passes. *>
struct Std430Problem {
    String message;
    SourceSpan span;
}

<* The base alignment of `type` under the std430 rules (language, section 5.2): a scalar at its size, a
   2-element vector at 2 elements, a 3- or 4-element vector at 4 elements, and a struct or an array at the
   largest alignment of its members or its element. With `uniform`, it is the extended alignment of a uniform
   buffer without uniformBufferStandardLayout (the std140 rules): a struct, an array, or a matrix is rounded up
   to a multiple of 16. The layout of `type` must be done. *>
fn uint TypeTable.std430_alignment(&self, TypeId type, bool uniform = false) {
    TypeInfo info = *self.get(type);
    switch (info.kind) {
        case VECTOR:
            uint scalar = self.get(info.element).size;
            return info.length == 2 ? scalar * 2 : scalar * 4;
        case MATRIX:
        case ARRAY:
            return round_to_16(self.std430_alignment(info.element, uniform), uniform);
        case TYPEDEF:
        case ENUM:
        case CONSTDEF:
        case BITSTRUCT:
            return self.std430_alignment(info.element, uniform);
        case STRUCT:
            uint alignment = 1;
            foreach (member : self.members_of(type)) {
                alignment = max(alignment, self.std430_alignment(member.type, uniform));
            }
            return round_to_16(alignment, uniform);
        default:
            return info.size > 0 ? info.size : 1;
    }
}

fn uint round_to_16(uint alignment, bool uniform) => uniform ? (alignment + 15) / 16 * 16 : alignment;

<* Why the C3 layout of `type` does not pass the std430 rules, or the std140 rules with `uniform`. With
   `indexed`, the type is also the element of an array in GPU memory, so its size must be a multiple of its
   alignment. A problem in a member is at the member; a problem of `type` itself is at `at`. The message is in
   the temporary allocator. The layout of `type` must be done. *>
fn Std430Problem TypeTable.std430_problem(&self, TypeId type, bool indexed = false, SourceSpan at = {}, bool uniform = false) {
    TypeInfo info = *self.get(type);
    String rules = uniform ? "std140" : "std430";
    uint alignment = self.std430_alignment(type, uniform);
    if (indexed && info.size % alignment != 0) {
        String message = string::tformat(
            "'GpuPtr{%s}' steps by %d bytes, but the %s rules need a multiple of %d", info.name, info.size, rules,
            alignment);
        return { message, at };
    }
    switch (info.kind) {
        case ARRAY:
            TypeInfo element = *self.get(info.element);
            uint element_alignment = uniform ? alignment : self.std430_alignment(info.element);
            if (element.size % element_alignment != 0) {
                String message = string::tformat(
                    "'%s' steps by %d bytes, but the %s rules need a multiple of %d", info.name, element.size, rules,
                    element_alignment);
                return { message, at };
            }
            return self.std430_problem(info.element, at: at, uniform: uniform);
        case MATRIX:
            uint column = self.get(info.element).size;
            uint column_alignment = uniform ? alignment : self.std430_alignment(info.element);
            if (column % column_alignment != 0) {
                String message = string::tformat(
                    "the columns of '%s' are %d bytes apart, but the %s rules need a multiple of %d", info.name,
                    column, rules, column_alignment);
                return { message, at };
            }
            return {};
        case TYPEDEF:
        case CONSTDEF:
            return self.std430_problem(info.element, at: at, uniform: uniform);
        case STRUCT:
            return self.std430_struct_problem(type, uniform);
        default:
            return {};
    }
}

<* True when a vector member at `offset` passes the relaxed block layout of Vulkan 1.1 and later: its offset is a
   multiple of its component size, and the vector does not cross a 16-byte boundary, or it starts at one when
   it is larger than 16 bytes. `spirv-val --target-env vulkan1.3` applies this rule to every block. *>
fn bool TypeTable.relaxed_vector(&self, TypeId type, uint offset) {
    TypeId flat = self.flat(type);
    TypeInfo info = *self.get(flat);
    if (info.kind != VECTOR || offset % self.get(info.element).size != 0) return false;
    if (info.size > 16) return offset % 16 == 0;
    return offset / 16 == (offset + info.size - 1) / 16;
}

fn Std430Problem TypeTable.std430_struct_problem(&self, TypeId type, bool uniform = false) {
    TypeInfo info = *self.get(type);
    String rules = uniform ? "std140" : "std430";
    ulong reserved_end = 0;
    String reserved_by;
    foreach (member : self.members_of(type)) {
        TypeInfo member_info = *self.get(member.type);
        uint alignment = self.std430_alignment(member.type, uniform);
        if (member.offset % alignment != 0 && !self.relaxed_vector(member.type, member.offset)) {
            String message = string::tformat(
                "'%s.%s' is at offset %d, but the %s rules need a multiple of %d for '%s'", info.name,
                member.name, member.offset, rules, alignment, member_info.name);
            return { message, member.span };
        }
        if (member.offset < reserved_end) {
            String message = string::tformat(
                "'%s.%s' is at offset %d, in the padding after '%s' that the %s rules reserve up to offset %d",
                info.name, member.name, member.offset, reserved_by, rules, reserved_end);
            return { message, member.span };
        }
        Std430Problem problem = self.std430_problem(member.type, at: member.span, uniform: uniform);
        if (problem.message.len > 0) return problem;
        TypeKind kind = self.kind(member.type);
        if (kind == STRUCT || kind == ARRAY || kind == MATRIX) {
            ulong end = (ulong)member.offset + member_info.size;
            reserved_end = (end + alignment - 1) / alignment * alignment;
            reserved_by = member.name;
        }
    }
    return {};
}

<* A physical load or store must name at least its widest scalar in the SPIR-V Aligned operand. *>
fn bool Checker.check_pointer_alignment(&self, TypeId type, SourceSpan span) {
    uint? required = self.scalar_alignment(type, span);
    if (catch required) return false;
    TypeInfo* info = self.types.get(type);
    if (info.alignment >= required) return true;
    self.error(span, "a GPU pointer to '%s' has alignment %d, but its widest scalar needs %d bytes of alignment. "
        "Remove '@packed' or use '@align(%d)' on the type", info.name, info.alignment, required, required);
    return false;
}

<* Find the widest scalar in a record, or return SOURCE_ERRORS for a misaligned member or array stride. *>
fn uint? Checker.scalar_alignment(&self, TypeId type, SourceSpan span) {
    TypeId flat = self.types.flat(type);
    TypeInfo info = *self.types.get(flat);
    switch (info.kind) {
        case STRUCT:
            uint alignment = 1;
            foreach (member : self.types.members_of(flat)) {
                uint required = self.scalar_alignment(member.type, member.span)!;
                if (member.offset % required != 0) {
                    self.error(member.span, "'%s.%s' is at offset %d, but its widest scalar needs a multiple of %d",
                        info.name, member.name, member.offset, required);
                    return c3slc::SOURCE_ERRORS~;
                }
                alignment = max(alignment, required);
            }
            return alignment;
        case ARRAY:
            uint required = self.scalar_alignment(info.element, span)!;
            uint stride = self.types.get(info.element).size;
            if (stride % required == 0) return required;
            self.error(span, "'%s' steps by %d bytes, but its widest scalar needs a multiple of %d",
                info.name, stride, required);
            return c3slc::SOURCE_ERRORS~;
        default:
            return max(1u, info.alignment);
    }
}
