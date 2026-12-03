module c3slc::spirv;

// Values from spirv.core.grammar.json of the Vulkan SDK 1.4.357 (SPIR-V 1.6, revision 7).
// A one-time script copied them from that file. Take new values from that file, not from memory.

const uint MAGIC = 0x07230203;
const uint VERSION_1_6 = 0x00010600;

const ushort OP_NAME = 5;
const ushort OP_MEMBER_NAME = 6;
const ushort OP_MEMORY_MODEL = 14;
const ushort OP_ENTRY_POINT = 15;
const ushort OP_EXECUTION_MODE = 16;
const ushort OP_CAPABILITY = 17;
const ushort OP_TYPE_VOID = 19;
const ushort OP_TYPE_BOOL = 20;
const ushort OP_TYPE_INT = 21;
const ushort OP_TYPE_FLOAT = 22;
const ushort OP_TYPE_VECTOR = 23;
const ushort OP_TYPE_ARRAY = 28;
const ushort OP_TYPE_STRUCT = 30;
const ushort OP_TYPE_POINTER = 32;
const ushort OP_TYPE_FUNCTION = 33;
const ushort OP_CONSTANT_TRUE = 41;
const ushort OP_CONSTANT_FALSE = 42;
const ushort OP_CONSTANT = 43;
const ushort OP_CONSTANT_NULL = 46;
const ushort OP_FUNCTION = 54;
const ushort OP_FUNCTION_PARAMETER = 55;
const ushort OP_FUNCTION_END = 56;
const ushort OP_FUNCTION_CALL = 57;
const ushort OP_VARIABLE = 59;
const ushort OP_LOAD = 61;
const ushort OP_STORE = 62;
const ushort OP_ACCESS_CHAIN = 65;
const ushort OP_DECORATE = 71;
const ushort OP_MEMBER_DECORATE = 72;
const ushort OP_VECTOR_EXTRACT_DYNAMIC = 77;
const ushort OP_VECTOR_SHUFFLE = 79;
const ushort OP_COMPOSITE_CONSTRUCT = 80;
const ushort OP_COMPOSITE_EXTRACT = 81;
const ushort OP_COPY_LOGICAL = 400;
const ushort OP_CONVERT_F_TO_U = 109;
const ushort OP_CONVERT_F_TO_S = 110;
const ushort OP_CONVERT_S_TO_F = 111;
const ushort OP_CONVERT_U_TO_F = 112;
const ushort OP_U_CONVERT = 113;
const ushort OP_S_CONVERT = 114;
const ushort OP_F_CONVERT = 115;
const ushort OP_CONVERT_U_TO_PTR = 120;
const ushort OP_BITCAST = 124;
const ushort OP_S_NEGATE = 126;
const ushort OP_F_NEGATE = 127;
const ushort OP_I_ADD = 128;
const ushort OP_F_ADD = 129;
const ushort OP_I_SUB = 130;
const ushort OP_F_SUB = 131;
const ushort OP_I_MUL = 132;
const ushort OP_F_MUL = 133;
const ushort OP_U_DIV = 134;
const ushort OP_S_DIV = 135;
const ushort OP_F_DIV = 136;
const ushort OP_U_MOD = 137;
const ushort OP_S_REM = 138;
const ushort OP_F_REM = 140;
const ushort OP_LOGICAL_EQUAL = 164;
const ushort OP_LOGICAL_NOT_EQUAL = 165;
const ushort OP_LOGICAL_OR = 166;
const ushort OP_LOGICAL_AND = 167;
const ushort OP_LOGICAL_NOT = 168;
const ushort OP_SELECT = 169;
const ushort OP_I_EQUAL = 170;
const ushort OP_I_NOT_EQUAL = 171;
const ushort OP_U_GREATER_THAN = 172;
const ushort OP_S_GREATER_THAN = 173;
const ushort OP_U_GREATER_THAN_EQUAL = 174;
const ushort OP_S_GREATER_THAN_EQUAL = 175;
const ushort OP_U_LESS_THAN = 176;
const ushort OP_S_LESS_THAN = 177;
const ushort OP_U_LESS_THAN_EQUAL = 178;
const ushort OP_S_LESS_THAN_EQUAL = 179;
const ushort OP_F_ORD_EQUAL = 180;
const ushort OP_F_UNORD_NOT_EQUAL = 183;
const ushort OP_F_ORD_LESS_THAN = 184;
const ushort OP_F_ORD_GREATER_THAN = 186;
const ushort OP_F_ORD_LESS_THAN_EQUAL = 188;
const ushort OP_F_ORD_GREATER_THAN_EQUAL = 190;
const ushort OP_SHIFT_RIGHT_LOGICAL = 194;
const ushort OP_SHIFT_RIGHT_ARITHMETIC = 195;
const ushort OP_SHIFT_LEFT_LOGICAL = 196;
const ushort OP_BITWISE_OR = 197;
const ushort OP_BITWISE_XOR = 198;
const ushort OP_BITWISE_AND = 199;
const ushort OP_NOT = 200;
const ushort OP_ALL = 155;
const ushort OP_ANY = 154;
const ushort OP_LOOP_MERGE = 246;
const ushort OP_SELECTION_MERGE = 247;
const ushort OP_LABEL = 248;
const ushort OP_BRANCH = 249;
const ushort OP_BRANCH_CONDITIONAL = 250;
const ushort OP_RETURN = 253;
const ushort OP_RETURN_VALUE = 254;
const ushort OP_UNREACHABLE = 255;

const uint CAPABILITY_SHADER = 1;
const uint CAPABILITY_INT8 = 39;
const uint CAPABILITY_INT16 = 22;
const uint CAPABILITY_INT64 = 11;
const uint CAPABILITY_FLOAT16 = 9;
const uint CAPABILITY_FLOAT64 = 10;
const uint CAPABILITY_PHYSICAL_STORAGE_BUFFER_ADDRESSES = 5347;
const uint CAPABILITY_STORAGE_BUFFER8_BIT_ACCESS = 4448;
const uint CAPABILITY_STORAGE_PUSH_CONSTANT8 = 4450;
const uint CAPABILITY_STORAGE_BUFFER16_BIT_ACCESS = 4433;
const uint CAPABILITY_STORAGE_PUSH_CONSTANT16 = 4435;

const uint ADDRESSING_MODEL_PHYSICAL_STORAGE_BUFFER64 = 5348;

const uint MEMORY_MODEL_GLSL450 = 1;

const uint EXECUTION_MODEL_GL_COMPUTE = 5;

const uint EXECUTION_MODE_LOCAL_SIZE = 17;

const uint STORAGE_CLASS_FUNCTION = 7;
const uint STORAGE_CLASS_INPUT = 1;
const uint STORAGE_CLASS_PUSH_CONSTANT = 9;
const uint STORAGE_CLASS_PHYSICAL_STORAGE_BUFFER = 5349;

const uint DECORATION_BLOCK = 2;
const uint DECORATION_OFFSET = 35;
const uint DECORATION_ARRAY_STRIDE = 6;
const uint DECORATION_BUILT_IN = 11;

const uint BUILT_IN_GLOBAL_INVOCATION_ID = 28;
const uint BUILT_IN_LOCAL_INVOCATION_ID = 27;
const uint BUILT_IN_LOCAL_INVOCATION_INDEX = 29;
const uint BUILT_IN_WORKGROUP_ID = 26;
const uint BUILT_IN_NUM_WORKGROUPS = 24;

const uint MEMORY_ACCESS_ALIGNED = 2;

// Atomic operations, barriers, and module variables.
const ushort OP_ATOMIC_LOAD = 227;
const ushort OP_ATOMIC_STORE = 228;
const ushort OP_ATOMIC_EXCHANGE = 229;
const ushort OP_ATOMIC_COMPARE_EXCHANGE = 230;
const ushort OP_ATOMIC_I_ADD = 234;
const ushort OP_ATOMIC_I_SUB = 235;
const ushort OP_ATOMIC_S_MIN = 236;
const ushort OP_ATOMIC_U_MIN = 237;
const ushort OP_ATOMIC_S_MAX = 238;
const ushort OP_ATOMIC_U_MAX = 239;
const ushort OP_ATOMIC_AND = 240;
const ushort OP_ATOMIC_OR = 241;
const ushort OP_ATOMIC_XOR = 242;
const ushort OP_CONTROL_BARRIER = 224;
const ushort OP_MEMORY_BARRIER = 225;
const ushort OP_CONSTANT_COMPOSITE = 44;
const uint CAPABILITY_INT64_ATOMICS = 12;
const uint STORAGE_CLASS_PRIVATE = 6;
const uint STORAGE_CLASS_WORKGROUP = 4;
const uint SCOPE_DEVICE = 1;
const uint SCOPE_WORKGROUP = 2;
const uint MEMORY_SEMANTICS_ACQUIRE_RELEASE = 8;
const uint MEMORY_SEMANTICS_UNIFORM_MEMORY = 64;
const uint MEMORY_SEMANTICS_WORKGROUP_MEMORY = 256;
const uint MEMORY_SEMANTICS_IMAGE_MEMORY = 2048;
