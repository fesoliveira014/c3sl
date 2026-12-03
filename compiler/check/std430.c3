module c3slc::check;

<* The base alignment of `type` under the std430 rules (language, section 5.2): a scalar at its size, a
   2-element vector at 2 elements, a 3- or 4-element vector at 4 elements, and a struct or an array at the
   largest alignment of its members or its element. The layout of `type` must be done. *>
fn uint TypeTable.std430_alignment(&self, TypeId type) {
    TypeInfo info = *self.get(type);
    switch (info.kind) {
        case VECTOR:
            uint scalar = self.get(info.element).size;
            return info.length == 2 ? scalar * 2 : scalar * 4;
        case ARRAY:
        case TYPEDEF:
        case ENUM:
        case CONSTDEF:
        case BITSTRUCT:
            return self.std430_alignment(info.element);
        case STRUCT:
            uint alignment = 1;
            foreach (member : self.members_of(type)) {
                alignment = max(alignment, self.std430_alignment(member.type));
            }
            return alignment;
        default:
            return info.size > 0 ? info.size : 1;
    }
}

<* Why the C3 layout of `type` does not pass the std430 rules, or an empty string. With `indexed`, the type
   is also the element of an array in GPU memory, so its size must be a multiple of its alignment. The
   result is in the temporary allocator. The layout of `type` must be done. *>
fn String TypeTable.std430_problem(&self, TypeId type, bool indexed = false) {
    TypeInfo info = *self.get(type);
    uint alignment = self.std430_alignment(type);
    if (indexed && info.size % alignment != 0) {
        return string::tformat(
            "'GpuPtr{%s}' steps by %d bytes, but the std430 rules need a multiple of %d", info.name, info.size,
            alignment);
    }
    switch (info.kind) {
        case ARRAY:
            TypeInfo element = *self.get(info.element);
            uint element_alignment = self.std430_alignment(info.element);
            if (element.size % element_alignment != 0) {
                return string::tformat(
                    "'%s' steps by %d bytes, but the std430 rules need a multiple of %d", info.name, element.size,
                    element_alignment);
            }
            return self.std430_problem(info.element);
        case TYPEDEF:
        case CONSTDEF:
            return self.std430_problem(info.element);
        case STRUCT:
            return self.std430_struct_problem(type);
        default:
            return "";
    }
}

fn String TypeTable.std430_struct_problem(&self, TypeId type) {
    TypeInfo info = *self.get(type);
    ulong reserved_end = 0;
    String reserved_by;
    foreach (member : self.members_of(type)) {
        TypeInfo member_info = *self.get(member.type);
        uint alignment = self.std430_alignment(member.type);
        if (member.offset % alignment != 0) {
            return string::tformat(
                "'%s.%s' is at offset %d, but the std430 rules need a multiple of %d for '%s'", info.name,
                member.name, member.offset, alignment, member_info.name);
        }
        if (member.offset < reserved_end) {
            return string::tformat(
                "'%s.%s' is at offset %d, in the padding after '%s' that the std430 rules reserve up to offset %d",
                info.name, member.name, member.offset, reserved_by, reserved_end);
        }
        String problem = self.std430_problem(member.type);
        if (problem.len > 0) return problem;
        TypeKind kind = self.kind(member.type);
        if (kind == STRUCT || kind == ARRAY) {
            ulong end = (ulong)member.offset + member_info.size;
            reserved_end = (end + alignment - 1) / alignment * alignment;
            reserved_by = member.name;
        }
    }
    return "";
}
