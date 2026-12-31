"""Check that SPIR-V says where each part of the data in GPU memory is.

`spirv-val` accepts a pointer into PhysicalStorageBuffer whose target is a
bare matrix, but such a matrix has no MatrixStride: SPIR-V puts it on struct
members only. Some drivers assume the stride then, and Mesa reads wrong data. So
this check follows each pointer that a module makes for a uniform buffer, a
storage buffer, the push block, and a GPU address, and reports:

- a matrix that is no struct member with ColMajor and a MatrixStride of one
  column,
- an array without an ArrayStride, or with one below the size of its element,
- a struct member without an Offset, or that overlaps the member before it,
- a bool, which has no size in memory,
- a load or a store through a GPU address without the Aligned operand, or
  with one that is no multiple of the largest scalar of the value,
- a store of a whole struct or array, a load of one through a GPU address, and an
  OpCopyLogical. All are valid, but the drivers of AMD for Windows crash on them.

The other check scripts call `problems` for each module that they compile.

Usage: python3 scripts/spirv_layout.py <SPIR-V file or directory> ...
"""

import pathlib
import struct
import sys

OP_TYPE_BOOL, OP_TYPE_INT, OP_TYPE_FLOAT, OP_TYPE_VECTOR, OP_TYPE_MATRIX = 20, 21, 22, 23, 24
OP_TYPE_ARRAY, OP_TYPE_RUNTIME_ARRAY, OP_TYPE_STRUCT, OP_TYPE_POINTER = 28, 29, 30, 32
OP_CONSTANT, OP_VARIABLE, OP_LOAD, OP_STORE = 43, 59, 61, 62
OP_ACCESS_CHAIN, OP_IN_BOUNDS_ACCESS_CHAIN = 65, 66
OP_DECORATE, OP_MEMBER_DECORATE, OP_CONVERT_U_TO_PTR, OP_BITCAST = 71, 72, 120, 124
OP_COPY_LOGICAL = 400
COL_MAJOR, ARRAY_STRIDE, MATRIX_STRIDE, OFFSET = 5, 6, 7, 35
UNIFORM, PUSH_CONSTANT, STORAGE_BUFFER, SHADER_RECORD, PHYSICAL_STORAGE_BUFFER = 2, 9, 12, 5343, 5349
EXPLICIT_LAYOUT = {UNIFORM, PUSH_CONSTANT, STORAGE_BUFFER, SHADER_RECORD, PHYSICAL_STORAGE_BUFFER}
MEMORY_ACCESS_ALIGNED = 2
SCALARS = {OP_TYPE_BOOL, OP_TYPE_INT, OP_TYPE_FLOAT, OP_TYPE_POINTER}
ADDRESS_SIZE = 8


class Module:
    def __init__(self, data):
        words = struct.unpack(f"<{len(data) // 4}I", data)
        self.types, self.constants, self.decorations, self.members = {}, {}, {}, {}
        self.code = []
        index = 5
        while index < len(words):
            count, op = words[index] >> 16, words[index] & 0xFFFF
            operands = words[index + 1:index + count]
            index += count
            if OP_TYPE_BOOL <= op <= OP_TYPE_POINTER:
                self.types[operands[0]] = (op, operands[1:])
            elif op == OP_CONSTANT:
                self.constants[operands[1]] = operands[2]
            elif op == OP_DECORATE:
                self.decorations.setdefault(operands[0], {})[operands[1]] = operands[2:]
            elif op == OP_MEMBER_DECORATE:
                self.members.setdefault(operands[:2], {})[operands[2]] = operands[3:]
            else:
                self.code.append((op, operands))

    def largest_scalar(self, type_id):
        op, operands = self.types[type_id]
        if op in SCALARS:
            return self.size(type_id)
        if op == OP_TYPE_STRUCT:
            return max((self.largest_scalar(member) for member in operands), default=1)
        return self.largest_scalar(operands[0])

    def size(self, type_id, matrix_stride=0):
        """The bytes from the start to the end of a type, without padding after it, or 0 for a type without a size in
        memory: a bool and a runtime array."""
        op, operands = self.types[type_id]
        if op in (OP_TYPE_INT, OP_TYPE_FLOAT):
            return operands[0] // 8
        if op == OP_TYPE_POINTER:
            return ADDRESS_SIZE
        if op == OP_TYPE_VECTOR:
            return self.size(operands[0]) * operands[1]
        if op == OP_TYPE_MATRIX:
            return matrix_stride * (operands[1] - 1) + self.size(operands[0])
        if op == OP_TYPE_ARRAY:
            stride = self.decorations.get(type_id, {}).get(ARRAY_STRIDE, (0,))[0]
            return stride * (self.constants[operands[1]] - 1) + self.size(operands[0], matrix_stride)
        if op == OP_TYPE_STRUCT:
            ends = [0]
            for index, member in enumerate(operands):
                layout = self.members.get((type_id, index), {})
                ends.append(layout.get(OFFSET, (0,))[0] + self.size(member, layout.get(MATRIX_STRIDE, (0,))[0]))
            return max(ends)
        return 0

    def layout_problems(self, type_id, member=None):
        """The problems of a type in GPU memory. `member` holds the decorations of the struct member that the type
        is in, through arrays only."""
        op, operands = self.types[type_id]
        if op == OP_TYPE_BOOL:
            return {"a bool, which has no size in memory"}
        if op == OP_TYPE_MATRIX:
            if member is None:
                return {"a matrix that is no struct member"}
            if COL_MAJOR not in member:
                return {"a matrix without ColMajor"}
            if member.get(MATRIX_STRIDE) != (self.size(operands[0]),):
                return {"a matrix without a MatrixStride of one column"}
        elif op in (OP_TYPE_ARRAY, OP_TYPE_RUNTIME_ARRAY):
            found = self.layout_problems(operands[0], member)
            stride = self.decorations.get(type_id, {}).get(ARRAY_STRIDE)
            if stride is None:
                return found | {"an array without an ArrayStride"}
            if stride[0] < self.size(operands[0], (member or {}).get(MATRIX_STRIDE, (0,))[0]):
                return found | {"an ArrayStride below the size of the element"}
            return found
        elif op == OP_TYPE_STRUCT:
            found, end = set(), 0
            for index, part in enumerate(operands):
                layout = self.members.get((type_id, index), {})
                found |= self.layout_problems(part, layout)
                if OFFSET not in layout:
                    found.add("a struct member without an Offset")
                    continue
                if layout[OFFSET][0] < end:
                    found.add("a struct member that overlaps the one before it")
                end = layout[OFFSET][0] + self.size(part, layout.get(MATRIX_STRIDE, (0,))[0])
            return found
        return set()

    def variable_problems(self, storage, pointee):
        """The problems of a buffer variable. A variable can be an array of blocks, which are descriptors: it has no
        ArrayStride."""
        op, operands = self.types[pointee]
        if storage in (UNIFORM, STORAGE_BUFFER) and op in (OP_TYPE_ARRAY, OP_TYPE_RUNTIME_ARRAY):
            pointee = operands[0]
        return self.layout_problems(pointee)

    def problems(self):
        found = set()
        addresses, records = {}, set()
        for op, operands in self.code:
            if op == OP_COPY_LOGICAL:
                found.add("an OpCopyLogical, on which AMD's drivers crash")
            if op == OP_VARIABLE:
                storage, pointee = self.types[operands[0]][1]
                if storage in EXPLICIT_LAYOUT:
                    found |= self.variable_problems(storage, pointee)
            elif op in (OP_CONVERT_U_TO_PTR, OP_BITCAST, OP_ACCESS_CHAIN, OP_IN_BOUNDS_ACCESS_CHAIN):
                kind, target = self.types[operands[0]]
                if kind == OP_TYPE_POINTER and target[0] in EXPLICIT_LAYOUT:
                    if self.types[target[1]][0] in (OP_TYPE_STRUCT, OP_TYPE_ARRAY):
                        records.add(operands[1])
                if kind != OP_TYPE_POINTER or target[0] != PHYSICAL_STORAGE_BUFFER:
                    continue
                addresses[operands[1]] = target[1]
                if op in (OP_CONVERT_U_TO_PTR, OP_BITCAST):
                    found |= self.layout_problems(target[1])
            elif op in (OP_LOAD, OP_STORE):
                pointer, access = (operands[2], operands[3:]) if op == OP_LOAD else (operands[0], operands[2:])
                if op == OP_STORE and pointer in records:
                    found.add("a store of a whole struct or array, on which AMD's drivers crash")
                if pointer not in addresses:
                    continue
                if op == OP_LOAD and self.types[addresses[pointer]][0] in (OP_TYPE_STRUCT, OP_TYPE_ARRAY):
                    found.add("a load of a whole struct or array through an address, on which AMD's drivers crash")
                if not access or not access[0] & MEMORY_ACCESS_ALIGNED:
                    found.add("an access through a GPU address without Aligned")
                elif access[1] & (access[1] - 1) or access[1] % max(1, self.largest_scalar(addresses[pointer])):
                    found.add(f"an access through a GPU address with the alignment {access[1]}")
        return sorted(found)


def problems(path):
    """What the SPIR-V file `path` does not say about the layout of its data in GPU memory, as a list of texts."""
    return Module(pathlib.Path(path).read_bytes()).problems()


def main(arguments):
    files = []
    for path in map(pathlib.Path, arguments):
        files += sorted(path.rglob("*.spv")) if path.is_dir() else [path]
    if not files:
        print("spirv_layout: no SPIR-V file", file=sys.stderr)
        return 2
    failed = 0
    for file in files:
        found = problems(file)
        if found:
            failed += 1
            print(f"{file}: {'; '.join(found)}")
    print(f"spirv_layout: {len(files) - failed} of {len(files)} modules lay out all their data in GPU memory")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
