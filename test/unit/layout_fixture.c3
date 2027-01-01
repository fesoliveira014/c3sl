module c3slc_test;
import c3slc::spirv @public;

<* The operands of the first instruction with an opcode from `first` to `last` whose operand `at` is `id`, or an
   empty slice. `op` receives its opcode. *>
fn uint[] defining_instruction(uint[] words, uint id, ushort first, ushort last, uint at = 0, ushort* op = null) {
    usz index = 5;
    while (index < words.len) {
        uint count = words[index] >> 16;
        ushort found = (ushort)(words[index] & 0xffff);
        if (found >= first && found <= last && words[index + 1 + at] == id) {
            if (op) *op = found;
            return words[index + 1:count - 1];
        }
        index += count;
    }
    return {};
}

<* True when the type `id` of a SPIR-V module is decorated with `decoration`, or its member `member`. *>
fn bool has_layout(uint[] words, uint id, uint decoration, int member = -1) {
    usz index = 5;
    while (index < words.len) {
        ushort op = (ushort)(words[index] & 0xffff);
        if (op == spirv::OP_DECORATE && member < 0) {
            if (words[index + 1] == id && words[index + 2] == decoration) return true;
        }
        if (op == spirv::OP_MEMBER_DECORATE && words[index + 1] == id && words[index + 2] == (uint)member) {
            if (words[index + 3] == decoration) return true;
        }
        index += (usz)(words[index] >> 16);
    }
    return false;
}

<* Fail when the type `id` in GPU memory has a matrix without a `MatrixStride`, an array without an `ArrayStride`,
   or a member without an `Offset`. `in_member` is true for a type in a struct member with a `MatrixStride`. *>
fn void assert_type_layout(uint[] words, uint id, bool in_member = false) {
    ushort op;
    uint[] type = defining_instruction(words, id, spirv::OP_TYPE_VOID, spirv::OP_TYPE_POINTER, op: &op);
    switch (op) {
        case spirv::OP_TYPE_MATRIX:
            assert(in_member, "a matrix in GPU memory has no MatrixStride");
        case spirv::OP_TYPE_ARRAY:
            assert(has_layout(words, id, spirv::DECORATION_ARRAY_STRIDE), "an array in GPU memory has no ArrayStride");
            assert_type_layout(words, type[1], in_member);
        case spirv::OP_TYPE_STRUCT:
            foreach (int index, member : type[1..]) {
                assert(has_layout(words, id, spirv::DECORATION_OFFSET, index), "a member in GPU memory has no Offset");
                assert_type_layout(words, member, has_layout(words, id, spirv::DECORATION_MATRIX_STRIDE, index));
            }
        default:
            break;
    }
}

<* The SPIR-V module `words` itself, after a check that each pointer that it makes from a GPU address says where the
   parts of its target are, and that no load from GPU memory takes a whole struct or array. `spirv-val` accepts a
   pointer to a bare matrix, which says nothing, and AMD's drivers for Windows crash on the load of a whole record
   (architecture, section 5). scripts/spirv_layout.py has the stricter check, for the shaders that the scripts
   compile. *>
fn uint[] checked_layout(uint[] words) {
    usz index = 5;
    while (index < words.len) {
        ushort op = (ushort)(words[index] & 0xffff);
        if (op == spirv::OP_CONVERT_U_TO_PTR || op == spirv::OP_BITCAST) {
            uint[] type = defining_instruction(words, words[index + 1], spirv::OP_TYPE_POINTER, spirv::OP_TYPE_POINTER);
            if (type.len > 0) assert_type_layout(words, type[2]);
        }
        // Only a load from GPU memory has a memory operand, `Aligned`.
        if (op == spirv::OP_LOAD && words[index] >> 16 > 4) {
            uint[] record = defining_instruction(words, words[index + 1], spirv::OP_TYPE_ARRAY, spirv::OP_TYPE_STRUCT);
            assert(record.len == 0, "a load takes a whole struct or array from GPU memory");
        }
        index += (usz)(words[index] >> 16);
    }
    return words;
}
