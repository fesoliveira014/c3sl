module c3slc::check @private;
import std::collections::list;
import c3sl, c3slc, c3slc::syntax @public;

typedef TypeId = uint;

<* The kinds of type. GENERIC_ARGS holds the arguments of an instance of a generic function; no value has it. *>
enum TypeKind {
    POISON,
    VOID,
    BOOL,
    INTEGER,
    FLOAT,
    VECTOR,
    ARRAY,
    POINTER,
    STRUCT,
    TYPEDEF,
    ENUM,
    CONSTDEF,
    BITSTRUCT,
    RESOURCE,
    RAY_QUERY,
    MATRIX,
    GENERIC_ARGS,
}

<* The kind of a RESOURCE type of the support library (language, section 4.6). *>
enum ResourceKind {
    NONE,
    SAMPLER,
    ACCELERATION_STRUCTURE,
    TEXTURE_2D,
    TEXTURE_3D,
    TEXTURE_CUBE,
    TEXTURE_2D_MS,
    IMAGE_2D,
    IMAGE_3D,
    TEXTURE_2D_ARRAY,
    TEXTURE_CUBE_ARRAY,
    IMAGE_2D_ARRAY,
    TEXTURE_BUFFER,
    IMAGE_BUFFER,
    INPUT_ATTACHMENT,
    INPUT_ATTACHMENT_MS,
}

<* A storage image format: its name in `@Format`, as in a GLSL layout qualifier, its SPIR-V `Image Format`
   value, and the scalar type of its texels. *>
struct ImageFormat {
    String name;
    uint value;
    TypeId texel;
}

const uint NO_FORMAT = 0;

// The SPIR-V `Image Format` values of the grammar of the Vulkan SDK 1.4.357, without the 64-bit formats.
const ImageFormat[] IMAGE_FORMATS = {
    { "rgba32f", 1, FLOAT_TYPE }, { "rgba16f", 2, FLOAT_TYPE }, { "r32f", 3, FLOAT_TYPE },
    { "rgba8", 4, FLOAT_TYPE }, { "rgba8_snorm", 5, FLOAT_TYPE }, { "rg32f", 6, FLOAT_TYPE },
    { "rg16f", 7, FLOAT_TYPE }, { "r11f_g11f_b10f", 8, FLOAT_TYPE }, { "r16f", 9, FLOAT_TYPE },
    { "rgba16", 10, FLOAT_TYPE }, { "rgb10_a2", 11, FLOAT_TYPE }, { "rg16", 12, FLOAT_TYPE },
    { "rg8", 13, FLOAT_TYPE }, { "r16", 14, FLOAT_TYPE }, { "r8", 15, FLOAT_TYPE },
    { "rgba16_snorm", 16, FLOAT_TYPE }, { "rg16_snorm", 17, FLOAT_TYPE }, { "rg8_snorm", 18, FLOAT_TYPE },
    { "r16_snorm", 19, FLOAT_TYPE }, { "r8_snorm", 20, FLOAT_TYPE }, { "rgba32i", 21, INT_TYPE },
    { "rgba16i", 22, INT_TYPE }, { "rgba8i", 23, INT_TYPE }, { "r32i", 24, INT_TYPE },
    { "rg32i", 25, INT_TYPE }, { "rg16i", 26, INT_TYPE }, { "rg8i", 27, INT_TYPE }, { "r16i", 28, INT_TYPE },
    { "r8i", 29, INT_TYPE }, { "rgba32ui", 30, UINT_TYPE }, { "rgba16ui", 31, UINT_TYPE },
    { "rgba8ui", 32, UINT_TYPE }, { "r32ui", 33, UINT_TYPE }, { "rgb10_a2ui", 34, UINT_TYPE },
    { "rg32ui", 35, UINT_TYPE }, { "rg16ui", 36, UINT_TYPE }, { "rg8ui", 37, UINT_TYPE },
    { "r16ui", 38, UINT_TYPE }, { "r8ui", 39, UINT_TYPE },
};

<* True when the SPIR-V image format `value` needs the `StorageImageExtendedFormats` capability: each format
   but the four-component and the 32-bit one-component formats of the base set. *>
fn bool is_extended_format(uint value) {
    return value >= 6 && !(value >= 21 && value <= 24) && !(value >= 30 && value <= 33);
}

<* True for a storage image or a storage texel buffer: a resource that is loaded and stored by coordinate. *>
fn bool ResourceKind.is_image(self)
    => self == IMAGE_2D || self == IMAGE_3D || self == IMAGE_2D_ARRAY || self == IMAGE_BUFFER;

<* True for a texel buffer: a resource of the `Dim` Buffer, with an integer index as its coordinate. *>
fn bool ResourceKind.is_texel_buffer(self) => self == TEXTURE_BUFFER || self == IMAGE_BUFFER;

<* True for an input attachment: the `Dim` SubpassData, read at the position of the fragment. *>
fn bool ResourceKind.is_input_attachment(self) => self == INPUT_ATTACHMENT || self == INPUT_ATTACHMENT_MS;

<* True for a texture or an image with layers: its coordinate and its size have one more component, the layer. *>
fn bool ResourceKind.is_layered(self) => self == TEXTURE_2D_ARRAY || self == TEXTURE_CUBE_ARRAY || self == IMAGE_2D_ARRAY;

enum LayoutState {
    NOT_STARTED,
    IN_PROGRESS,
    DONE,
}

// The fixed ids of the built-in types, in the order of init_type_table.
// POISON_TYPE is the type of an expression with an error. It stops further messages about that expression.
const TypeId POISON_TYPE = (TypeId)0;
const TypeId VOID_TYPE = (TypeId)1;
const TypeId BOOL_TYPE = (TypeId)2;
const TypeId ICHAR_TYPE = (TypeId)3;
const TypeId CHAR_TYPE = (TypeId)4;
const TypeId SHORT_TYPE = (TypeId)5;
const TypeId USHORT_TYPE = (TypeId)6;
const TypeId INT_TYPE = (TypeId)7;
const TypeId UINT_TYPE = (TypeId)8;
const TypeId LONG_TYPE = (TypeId)9;
const TypeId ULONG_TYPE = (TypeId)10;
const TypeId FLOAT16_TYPE = (TypeId)11;
const TypeId FLOAT_TYPE = (TypeId)12;
const TypeId DOUBLE_TYPE = (TypeId)13;

<* A declaration in one of the syntax trees of a compilation. *>
struct DeclRef {
    uint file;
    DeclId decl;
}

<* One type. `element` is the element of a vector, an array, or a pointer, and the backing type of a typedef,
   an enum, a constdef, or a bitstruct. A struct made from a generic declaration has its arguments in
   `TypeTable.args`. `is_gpu_ptr` marks a `GpuPtr` and a `GpuConstPtr`, and `is_read_only` a `GpuConstPtr`.
   `is_atomic` marks `Atomic{Type}` of `std::atomic`: a struct with the one member `data`, of the type
   `element`, that the table makes itself. `is_gpu_address` marks the typedef `GpuAddress` of the support
   library. `is_buffer_array` marks the array of buffers of a buffer binding with `@BufferArray`: an ARRAY
   whose elements are buffers, each with its own descriptor (language, section 9.1). `format` is the SPIR-V
   image format of a storage image type with `@Format`, or NO_FORMAT (language, section 9). *>
struct TypeInfo {
    TypeKind kind;
    String name;
    uint size;
    uint alignment;
    bool is_signed;
    bool is_inline;
    bool is_gpu_ptr;
    bool is_read_only;
    bool is_atomic;
    bool is_gpu_address;
    bool is_buffer_array;
    ResourceKind resource;
    uint format;
    LayoutState state;
    TypeId element;
    uint length;
    DeclRef decl;
    uint args_start;
    uint args_count;
    MemberInfo[] members;
}

<* One member of a struct. `access` holds the modes of its access attributes (language, section 7). *>
struct MemberInfo {
    String name;
    TypeId type;
    uint offset;
    SourceSpan span;
    c3sl::AccessFlags access;
}

struct TypeTable {
    Allocator allocator;
    List{TypeInfo} types;
    // The members of each struct, a block of its own: a check walks one while it completes other structs.
    List{MemberInfo[]} members;
    List{TypeId} args;
    List{String} names;
}

fn void init_type_table(TypeTable* table, Allocator allocator) {
    table.allocator = allocator;
    table.types.init(allocator);
    table.members.init(allocator);
    table.args.init(allocator);
    table.names.init(allocator);
    table.types.push({ .kind = POISON, .name = "<error>", .state = DONE });
    table.types.push({ .kind = VOID, .name = "void", .state = DONE });
    table.types.push({ .kind = BOOL, .name = "bool", .size = 1, .alignment = 1, .state = DONE });
    table.add_scalar(INTEGER, "ichar", 1, true);
    table.add_scalar(INTEGER, "char", 1, false);
    table.add_scalar(INTEGER, "short", 2, true);
    table.add_scalar(INTEGER, "ushort", 2, false);
    table.add_scalar(INTEGER, "int", 4, true);
    table.add_scalar(INTEGER, "uint", 4, false);
    table.add_scalar(INTEGER, "long", 8, true);
    table.add_scalar(INTEGER, "ulong", 8, false);
    table.add_scalar(FLOAT, "float16", 2, true);
    table.add_scalar(FLOAT, "float", 4, true);
    table.add_scalar(FLOAT, "double", 8, true);
}

fn void destroy_type_table(TypeTable* table) {
    foreach (&name : table.names) name.free(table.allocator);
    table.names.free();
    table.types.free();
    foreach (block : table.members) alloc::free(table.allocator, block.ptr);
    table.members.free();
    table.args.free();
}

fn void TypeTable.add_scalar(&self, TypeKind kind, String name, uint size, bool is_signed) {
    self.types.push({
        .kind      = kind,
        .name      = name,
        .size      = size,
        .alignment = size,
        .is_signed = is_signed,
        .state     = DONE,
    });
}

fn TypeInfo* TypeTable.get(&self, TypeId id) => self.types.get_ref((sz)id);

fn TypeId TypeTable.add(&self, TypeInfo info) {
    self.types.push(info);
    return (TypeId)(self.types.len() - 1);
}

<* A copy of `text` that lives as long as the table. *>
fn String TypeTable.own(&self, String text) {
    String copy = text.copy(self.allocator);
    self.names.push(copy);
    return copy;
}

fn TypeId[] TypeTable.args_of(&self, TypeId id) {
    TypeInfo* info = self.get(id);
    return self.args.array_view()[info.args_start:info.args_count];
}

fn MemberInfo[] TypeTable.members_of(&self, TypeId id) {
    return self.get(id).members;
}

<* Copy the members of a struct to a block that stays where it is until the table is freed. *>
fn MemberInfo[] TypeTable.keep_members(&self, MemberInfo[] members) {
    if (!members.len) return {};
    MemberInfo[] block = alloc::new_array(self.allocator, MemberInfo, members.len);
    block[..] = members[..];
    self.members.push(block);
    return block;
}

fn TypeId TypeTable.find_composite(&self, TypeKind kind, TypeId element, uint length) {
    foreach (index, &info : self.types) {
        if (info.kind == kind && info.element == element && info.length == length && !info.is_buffer_array) {
            return (TypeId)index;
        }
    }
    return POISON_TYPE;
}

fn TypeId TypeTable.vector(&self, TypeId element, uint length) {
    TypeId found = self.find_composite(VECTOR, element, length);
    if (found != POISON_TYPE) return found;
    TypeInfo* inner = self.get(element);
    return self.add({
        .kind      = VECTOR,
        .name      = self.own(string::tformat("%s[<%d>]", inner.name, length)),
        .size      = inner.size * length,
        .alignment = inner.alignment,
        .is_signed = inner.is_signed,
        .state     = DONE,
        .element   = element,
        .length    = length,
    });
}

<* A matrix type of `std::math` with `count` columns of `count` elements of `scalar` (language, section 4.2).
   `element` is the column vector and `length` the number of columns. The C3 layout has the size of all
   elements and the alignment of one element. *>
fn TypeId TypeTable.matrix(&self, TypeId scalar, uint count) {
    TypeId column = self.vector(scalar, count);
    TypeId found = self.find_composite(MATRIX, column, count);
    if (found != POISON_TYPE) return found;
    TypeInfo inner = *self.get(scalar);
    String name;
    switch {
        case scalar == FLOAT_TYPE: name = string::tformat("Matrix%df", count);
        case scalar == DOUBLE_TYPE: name = string::tformat("Matrix%d", count);
        default: name = string::tformat("Matrix%dx%d{%s}", count, count, inner.name);
    }
    return self.add({
        .kind      = MATRIX,
        .name      = self.own(name),
        .size      = inner.size * count * count,
        .alignment = inner.alignment,
        .is_signed = true,
        .state     = DONE,
        .element   = column,
        .length    = count,
    });
}

<* The type `Atomic{value}` of `std::atomic` (language, section 17.3). C3 declares it as a struct with one
   member `data`, so it has the layout of `value`. *>
fn TypeId TypeTable.atomic(&self, TypeId value) {
    foreach (index, &info : self.types) {
        if (info.is_atomic && info.element == value) return (TypeId)index;
    }
    TypeInfo inner = *self.get(value);
    MemberInfo[1] data = { { .name = "data", .type = value } };
    return self.add({
        .kind         = STRUCT,
        .name         = self.own(string::tformat("Atomic{%s}", inner.name)),
        .size         = inner.size,
        .alignment    = inner.alignment,
        .state        = DONE,
        .element      = value,
        .members      = self.keep_members(&data),
        .is_atomic    = true,
    });
}

<* An array type. The size is known only when the layout of the element is done. *>
fn TypeId TypeTable.array(&self, TypeId element, uint length) {
    TypeId found = self.find_composite(ARRAY, element, length);
    if (found != POISON_TYPE) return found;
    TypeInfo* inner = self.get(element);
    String name = length == 0 ? string::tformat("%s[]", inner.name) : string::tformat("%s[%d]", inner.name, length);
    return self.add({
        .kind      = ARRAY,
        .name      = self.own(name),
        .size      = inner.size * length,
        .alignment = inner.alignment,
        .state     = inner.state,
        .element   = element,
        .length    = length,
    });
}

<* The array of buffers of a buffer binding with `@BufferArray`: `length` buffers of the type `element`, or an
   array without a length when `length` is 0. It is another type than the array of the same element. *>
fn TypeId TypeTable.buffer_array(&self, TypeId element, uint length) {
    foreach (index, &info : self.types) {
        if (info.is_buffer_array && info.element == element && info.length == length) return (TypeId)index;
    }
    TypeId array = self.array(element, length);
    TypeInfo info = *self.get(array);
    info.is_buffer_array = true;
    return self.add(info);
}

<* The storage image type `image` with the SPIR-V image format `format`. It is another type than `image`, so
   that its SPIR-V type carries the format. *>
fn TypeId TypeTable.formatted(&self, TypeId image, uint format) {
    TypeInfo info = *self.get(image);
    foreach (index, &other : self.types) {
        bool same = other.kind == RESOURCE && other.resource == info.resource && other.args_start == info.args_start;
        if (same && other.format == format) {
            return (TypeId)index;
        }
    }
    info.format = format;
    return self.add(info);
}

fn TypeId TypeTable.pointer(&self, TypeId element) {
    TypeId found = self.find_composite(POINTER, element, 0);
    if (found != POISON_TYPE) return found;
    return self.add({
        .kind      = POINTER,
        .name      = self.own(string::tformat("%s*", self.get(element).name)),
        .size      = 8,
        .alignment = 8,
        .state     = DONE,
        .element   = element,
    });
}

fn TypeKind TypeTable.kind(&self, TypeId id) => self.get(id).kind;

fn String TypeTable.name(&self, TypeId id) => self.get(id).name;

<* The type that arithmetic uses: a typedef or a constdef is replaced by its underlying type. *>
fn TypeId TypeTable.flat(&self, TypeId id) {
    while (true) {
        TypeInfo* info = self.get(id);
        if (info.kind != TYPEDEF && info.kind != CONSTDEF) return id;
        id = info.element;
    }
}

fn bool TypeTable.is_integer(&self, TypeId id) => self.kind(id) == INTEGER;

<* True when a value of the type `id` can select a resource or GPU memory: an integer, an enum, a bitstruct, a
   `GpuPtr`, or an array of them (language, section 7). *>
fn bool TypeTable.can_select(&self, TypeId id) {
    TypeInfo* info = self.get(self.flat(id));
    switch (info.kind) {
        case INTEGER:
        case ENUM:
        case BITSTRUCT:
            return true;
        case STRUCT:
            return info.is_gpu_ptr;
        case ARRAY:
            return self.can_select(info.element);
        default:
            return false;
    }
}

fn bool TypeTable.is_float(&self, TypeId id) => self.kind(id) == FLOAT;

fn bool TypeTable.is_numeric(&self, TypeId id) {
    TypeKind kind = self.kind(id);
    return kind == INTEGER || kind == FLOAT;
}

fn bool TypeTable.is_signed(&self, TypeId id) => self.get(id).is_signed;

fn uint TypeTable.bits(&self, TypeId id) => self.get(id).size * 8;

<* The element type of a vector, or the type itself. *>
fn TypeId TypeTable.scalar_of(&self, TypeId id) {
    TypeInfo* info = self.get(id);
    return info.kind == VECTOR ? info.element : id;
}

fn bool TypeTable.is_vector(&self, TypeId id) => self.kind(id) == VECTOR;

fn bool TypeTable.is_poison(&self, TypeId id) => id == POISON_TYPE;

<* The member of a struct with the name `name`, or -1. *>
fn int TypeTable.member_index(&self, TypeId id, String name) {
    foreach (index, member : self.members_of(id)) {
        if (member.name == name) return (int)index;
    }
    return -1;
}

fn uint align_up(uint value, uint alignment) {
    if (alignment <= 1) return value;
    return (value + alignment - 1) / alignment * alignment;
}
