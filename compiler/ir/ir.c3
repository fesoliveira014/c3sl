module c3slc::ir;
import std::collections::list;
import c3sl, c3slc, c3slc::check @public;

typedef ValueId = uint;
typedef SlotId = uint;
typedef BlockId = uint;
typedef ItemId = uint;

const ValueId NO_VALUE = (ValueId)0;
const BlockId NO_BLOCK = (BlockId)0;
const ItemId NO_ITEM = (ItemId)0;
<* In `a` of a RESOURCE_METHOD of an atomic method: the index of the image is not a constant. *>
const uint IMAGE_ATOMIC_NON_UNIFORM = 0x10000;
const uint IMAGE_ATOMIC_UNIFORM_INDEX = 0x20000;

<* The instructions. `a`, `b`, `c`, and the argument list of an `Inst` mean:
   CONSTANT: a = index into `Module.constants`. ZERO: no operands; the zero value of the type.
   PARAM: a = parameter index. INPUT: a = parameter index of an entry point (the push block or a built-in).
   LOAD: a = slot; args = path. STORE: a = slot, b = value; args = path; the type is void.
   GLOBAL_LOAD and GLOBAL_STORE: the same, with a = module variable.
   GPU_LOAD: a = address, b = alignment, c = 1 for a read through a `GpuConstPtr`. The optimizer can add a path:
   `record` is then the type at the address, and args are constant part numbers in it (architecture, section 5).
   GPU_STORE: a = address, b = value, c = alignment.
   GPU_ATOMIC: a = address, b = AtomicKind; args = the values (for COMPARE_EXCHANGE: the compare value, then
   the new value). GLOBAL_ATOMIC: a = module variable, b = AtomicKind, c = path length; args = path, then the
   values. The type is the result, or void for STORE.
   BARRIER: a = 1 for `workgroup_barrier`, 2 for `subgroup_barrier`, 0 for `memory_barrier`; b = the
   BarrierMemory bits.
   ARRAY_LENGTH: a = the module variable of a storage buffer that holds an array without a length; args = the
   index of the buffer in an array of buffers, or nothing; the type is uint.
   MESH_OUTPUTS: a, b = the vertex and the primitive count. EMIT_MESH_TASKS: a, b, c = the group counts; it
   ends the invocation.
   SLOT_POINTER: a = slot; the type is the type of the slot. An argument of a CALL uses it to pass the slot to
   a parameter with `by_pointer`, and RAY_QUERY_METHOD uses it for the ray query.
   RAY_QUERY_METHOD: a = RayQueryMethod; args = a SLOT_POINTER of the ray query, then the arguments.
   RAY_FUNCTION: a = RayFunction; b = the module variable of the payload of TRACE_RAY or the data of
   EXECUTE_CALLABLE; args = the other arguments, in the order of the parameters. IGNORE_INTERSECTION and
   TERMINATE_RAY end the invocation.
   Binary operations: a, b. Comparisons: a, b; the type is bool. NEG, BIT_NOT, NOT, CONVERT, SPLAT: a.
   EXTRACT: a = composite, b = constant index. EXTRACT_DYNAMIC: a = vector, b = index value.
   SHUFFLE: a, b = vectors; args = component numbers, as in OpVectorShuffle. CONSTRUCT: args = parts.
   CALL: a = function index; args = arguments.
   MERGE: the value of a variable where control flow joins; it becomes OpPhi. Only the optimizer makes it
   (architecture, section 5). args = one value for each edge into the join, by position, or NO_VALUE for an
   edge that the code does not have. After an IF: the end of the then block, then the end of the else block, or
   the IF itself when it has no else block. First in the condition block of a LOOP, for the loop header: the
   value on entry, then the value at the end of the continue block. First in the continue block: one value for
   each CONTINUE of the loop in the order of the code, then the end of the body. After a LOOP: the end of the
   condition block, one value for each BREAK of the loop in the order of the code, then the end of the continue
   block. A CONTINUE inside a SWITCH that is inside the loop counts; one inside a nested LOOP does not. After a
   SWITCH: the SWITCH itself when it has no default body, then for each body in order, one value for each BREAK
   of the switch in the order of the code and the end of the body.
   `uniform_index` is set by `mark_uniform_indexes` on GLOBAL_LOAD, GLOBAL_STORE, GLOBAL_ATOMIC, and ARRAY_LENGTH
   when the first step of the path comes from `c3sl::uniform` calls and constants. *>
enum Op {
    NONE,
    CONSTANT,
    ZERO,
    PARAM,
    INPUT,
    LOAD,
    STORE,
    GLOBAL_LOAD,
    GLOBAL_STORE,
    GPU_LOAD,
    GPU_STORE,
    GPU_ATOMIC,
    GLOBAL_ATOMIC,
    ARRAY_LENGTH,
    BARRIER,
    DISCARD,
    DEMOTE,
    IS_HELPER_INVOCATION,
    UNIFORM,
    MESH_OUTPUTS,
    EMIT_MESH_TASKS,
    DERIVATIVE,
    SUBGROUP,
    RESOURCE,
    RESOURCE_METHOD,
    RAY_QUERY_METHOD,
    RAY_FUNCTION,
    MATH,
    SLOT_POINTER,
    ADD,
    SUB,
    MUL,
    DIV,
    REM,
    BIT_AND,
    BIT_OR,
    BIT_XOR,
    SHL,
    SHR,
    EQ,
    NE,
    LT,
    LE,
    GT,
    GE,
    NEG,
    BIT_NOT,
    NOT,
    CONVERT,
    SPLAT,
    EXTRACT,
    EXTRACT_DYNAMIC,
    SHUFFLE,
    CONSTRUCT,
    CALL,
    MERGE,
}

enum ItemKind {
    INST,
    IF,
    LOOP,
    BREAK,
    CONTINUE,
    RETURN,
    SWITCH,
    NEXTCASE,
}

struct Inst {
    Op op;
    TypeId type;
    uint a;
    uint b;
    uint c;
    uint args_start;
    uint args_count;
    bool uniform_index;
    // Keep the source function's arithmetic rule when a call is inlined.
    bool no_contraction;
    TypeId record;
}

<* One item of a block. INST: `value` is the instruction. IF: `value` is the condition, `first` the then
   block, `second` the else block or NO_BLOCK. LOOP: `first` is the condition block and `value` its
   condition, or NO_VALUE for a loop without one; `second` is the body; `third` is the continue block;
   `back` is the condition at its end, or NO_VALUE. RETURN: `value` is the result or NO_VALUE. SWITCH:
   `value` is the selector, an integer, and `index` the switch in `Function.switches`. NEXTCASE ends a body of
   the innermost switch and goes on to its next body. `span` is the first token of the statement that made
   the item, or has the length 0 when no statement made it. *>
struct Item {
    ItemKind kind;
    SourceSpan span;
    ValueId value;
    BlockId first;
    BlockId second;
    BlockId third;
    ValueId back;
    uint index;
    ItemId next;
}

<* One integer value of a switch selector and the body that it selects. `literal` holds the bits of the value
   at the width of the selector. *>
struct SwitchTarget {
    ulong literal;
    uint body;
}

<* A switch: its targets in `Function.switch_targets` and its bodies, in source order, in
   `Function.switch_bodies`. `default_body` is the body of `default`, or -1 when the switch has none. *>
struct SwitchInfo {
    uint targets_start;
    uint targets_count;
    uint bodies_start;
    uint bodies_count;
    int default_body;
}

struct Block {
    ItemId first;
    ItemId last;
}

<* A local variable. `pointer_param` is a parameter index + 1 when the slot is the memory of a `by_pointer`
   parameter, or 0. A slot whose type is a local pointer has no memory. `span` is the name in the declaration
   of the variable, or has the length 0 for a temporary. *>
struct Slot {
    String name;
    TypeId type;
    uint pointer_param;
    SourceSpan span;
}

<* A module variable. `constant` is the first value of a `tlocal` variable, an index + 1 into
   `Module.constants`, or 0 for zero. `noinit` is set for a workgroup variable without a first value. A binding
   has the access modes of its access attributes in `access`, and `span` is its name. *>
struct Global {
    String name;
    TypeId type;
    GlobalKind kind;
    bool noinit;
    bool dynamic;
    uint constant;
    uint set;
    uint binding;
    uint attachment_index;
    uint parts_start;
    uint parts_count;
    c3sl::AccessFlags access;
    SourceSpan span;
}

<* A parameter. With `by_pointer`, the caller passes the memory of one of its slots of the type `type`. The
   inputs of an INTERFACE parameter of an entry point are in `Function.io`. A MESH_OUTPUT or a TASK_PAYLOAD
   parameter is the module variable `global` - 1. *>
struct Param {
    String name;
    TypeId type;
    ParamRole role;
    bool by_pointer;
    uint global;
}

<* A type that a function reads or writes in GPU memory. `indexed` is true when the function selects an
   element of an array of it, as in `ptr[i]`. `uniform` is true for the type of a uniform buffer, which has the
   layout rules of a uniform buffer (language, section 9.1). *>
struct GpuUse {
    TypeId type;
    bool indexed;
    bool uniform;
}

<* One function. Index 0 of `insts`, `items`, and `blocks` is unused, so 0 can mean "none". `gpu_uses`
   lists the types that the function reads or writes in GPU memory, apart from its push block. `io` lists the
   inputs and outputs of an entry point. During the lowering, `span` is the source position that `add_item`
   gives to each new item. `name_span` is the name in the declaration of the function. `call_sites` counts the
   calls of the function in the program before the optimizer runs. `accesses` holds the accesses of resources
   and memory that `infer_access` finds before the optimizer runs. *>
struct Function {
    String name;
    String module_name;
    TypeId result;
    Stage stage;
    uint[3] local_size;
    uint[2] mesh_limits;
    uint mesh_index_count;
    bool early_fragment_tests;
    bool depth_less;
    BlockId body;
    List{GpuUse} gpu_uses;
    List{IoVar} io;
    List{Param} params;
    List{Slot} slots;
    List{Inst} insts;
    List{uint} args;
    List{Item} items;
    List{Block} blocks;
    List{SwitchInfo} switches;
    List{SwitchTarget} switch_targets;
    List{BlockId} switch_bodies;
    SourceSpan span;
    SourceSpan name_span;
    uint call_sites;
    List{AccessUse} accesses;
}

<* The IR of a compilation. It uses the type table of the checker. Destroy it with destroy_module.
   `narrow_addresses` asks the writer for the 32-bit form of a build without shaderInt64 (language, section
   17.6). `optimized` is set by optimize_module; the writer then uses the parts of a composite that the code only
   takes apart (architecture, section 5). *>
struct Module {
    Allocator allocator;
    TypeTable* types;
    List{ConstValue} constants;
    List{Global} globals;
    List{IoVar} mesh_parts;
    List{Function} functions;
    AccessTable access;
    bool narrow_addresses;
    bool optimized;
}

fn Module create_module(Allocator allocator, TypeTable* types) {
    Module program = { .allocator = allocator, .types = types };
    program.constants.init(allocator);
    program.globals.init(allocator);
    program.mesh_parts.init(allocator);
    program.functions.init(allocator);
    program.access.origins.init(allocator);
    program.access.sequences.init(allocator);
    program.access.words.init(allocator);
    return program;
}

fn void destroy_module(Module* program) {
    foreach (&function : program.functions) {
        function.gpu_uses.free();
        function.io.free();
        function.params.free();
        function.slots.free();
        function.insts.free();
        function.args.free();
        function.items.free();
        function.blocks.free();
        function.switches.free();
        function.switch_targets.free();
        function.switch_bodies.free();
        function.accesses.free();
    }
    program.functions.free();
    program.access.origins.free();
    program.access.sequences.free();
    program.access.words.free();
    program.globals.free();
    program.mesh_parts.free();
    program.constants.free();
}

fn uint Module.add_function(&self, String name, String module_name, TypeId result) {
    Function function = { .name = name, .module_name = module_name, .result = result };
    function.gpu_uses.init(self.allocator);
    function.io.init(self.allocator);
    function.params.init(self.allocator);
    function.slots.init(self.allocator);
    function.insts.init(self.allocator);
    function.args.init(self.allocator);
    function.items.init(self.allocator);
    function.blocks.init(self.allocator);
    function.switches.init(self.allocator);
    function.switch_targets.init(self.allocator);
    function.switch_bodies.init(self.allocator);
    function.accesses.init(self.allocator);
    function.insts.push({});
    function.items.push({});
    function.blocks.push({});
    function.body = function.add_block();
    self.functions.push(function);
    return (uint)self.functions.len() - 1;
}

fn uint Module.add_constant(&self, ConstValue value) {
    self.constants.push(value);
    return (uint)self.constants.len() - 1;
}

fn Inst* Function.inst(&self, ValueId id) => self.insts.get_ref((sz)id);

fn Item* Function.item(&self, ItemId id) => self.items.get_ref((sz)id);

fn Block* Function.block(&self, BlockId id) => self.blocks.get_ref((sz)id);

fn uint[] Function.args_of(&self, Inst* inst) => self.args.array_view()[inst.args_start:inst.args_count];

fn TypeId Function.type_of(&self, ValueId id) => self.insts[(sz)id].type;

fn BlockId Function.add_block(&self) {
    self.blocks.push({});
    return (BlockId)(self.blocks.len() - 1);
}

fn SlotId Function.add_slot(&self, String name, TypeId type, SourceSpan span = {}) {
    self.slots.push({ .name = name, .type = type, .span = span });
    return (SlotId)(self.slots.len() - 1);
}

fn ItemId Function.add_item(&self, BlockId block, Item item) {
    item.span = self.span;
    self.items.push(item);
    ItemId id = (ItemId)(self.items.len() - 1);
    Block* target = self.block(block);
    if (target.last == NO_ITEM) {
        target.first = id;
    } else {
        self.item(target.last).next = id;
    }
    target.last = id;
    return id;
}

<* Add an instruction at the end of `block`. *>
fn ValueId Function.emit(&self, BlockId block, Inst inst, uint[] args = {}) {
    inst.args_start = (uint)self.args.len();
    inst.args_count = (uint)args.len;
    foreach (arg : args) self.args.push(arg);
    self.insts.push(inst);
    ValueId value = (ValueId)(self.insts.len() - 1);
    self.add_item(block, { .kind = INST, .value = value });
    return value;
}
