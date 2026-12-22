module c3slc::ir;
import std::collections::list, std::math;
import c3slc, c3slc::check @public, c3slc::syntax @public;

const uint MAX_PATH = 16;
const uint BIT_FIELD_PLACE = 1 << 16;

enum PlaceKind {
    SLOT,
    GLOBAL,
    GPU,
    VALUE,
}

<* Something that an expression can read and, when it is assignable, write. SLOT: a part of a slot,
   selected by `path` (index values). GLOBAL: the same for the module variable `slot`. GPU: GPU memory at
   `address` + `offset`, aligned to `align`; `read_only` when a `GpuConstPtr` gives the address. VALUE: the
   value `value`. `type` is the type of the selected part.
   `swizzle` selects components of a vector part, as in `ExprFacts.index` of a SWIZZLE, or is 0. When `bits`
   is not 0, the place is a field of the bitstruct `type`, of the type `field`: `bits` has the low bit in bits
   0 to 7, the high bit in bits 8 to 15, and BIT_FIELD_PLACE. *>
struct Place {
    PlaceKind kind;
    TypeId type;
    SlotId slot;
    uint[MAX_PATH] path;
    uint path_count;
    ValueId address;
    ulong offset;
    uint align;
    bool read_only;
    ValueId value;
    uint swizzle;
    uint bits;
    TypeId field;
}

<* The form of the target of a pointer parameter, which selects one copy of the function (architecture,
   section 5). `type` is the type of the target. SLOT: a part of a slot of the caller with the type `root`.
   GLOBAL: a part of the module variable `global`. GPU: GPU memory with the alignment `align`. `steps` holds
   each index of the path that is a constant, or -1 for an index that the caller passes as a value. *>
struct PointerForm {
    PlaceKind kind;
    TypeId type;
    TypeId root;
    uint global;
    uint align;
    uint path_count;
    long[MAX_PATH] steps;
}

<* One copy of a function with pointer parameters: the checker function, the IR function, and its forms. *>
struct Specialization {
    uint function;
    uint target;
    uint forms_start;
    uint forms_count;
}

<* A loop or a `switch` that a `break` or a `continue` can leave. `mark` is the length of `defers` at its
   start. *>
struct ExitTarget {
    uint mark;
    String label;
    bool is_loop;
}

<* A far exit that leaves the target at `position` on its way to a target further out. `code` is its value in
   the exit slot. *>
struct PendingExit {
    uint position;
    uint code;
}

struct Lowerer {
    Checker* checker;
    TypeTable* types;
    Module* program;
    List{uint} function_map;
    List{PointerForm} forms;
    List{Specialization} specializations;
    List{Place} pointers;
    List{StmtId} defers;
    List{ExitTarget} targets;
    List{PendingExit} pending;
    SlotId exit_slot;
    uint function;
    uint file;
    FunctionInfo info;
    BlockId block;
    bool terminated;
}

<* Lower every function that the checker checked. Call it only when the checker found no error.
   @param [&inout] checker : "A checker after check_program."
   @param allocator : "Allocator for the IR."
   @return "The IR. Destroy it with destroy_module." *>
fn Module lower_program(Checker* checker, Allocator allocator) {
    Module program = create_module(allocator, &checker.types);
    @pool() {
        Lowerer lowerer = { .checker = checker, .types = &checker.types, .program = &program };
        foreach (&global : checker.globals) {
            uint constant = 0;
            if (global.constant != 0) constant = lowerer.add_constant(checker.constants[(sz)global.constant - 1]) + 1;
            program.globals.push({
                .name     = global.name,
                .type     = global.type,
                .kind     = global.kind,
                .noinit   = global.noinit,
                .dynamic  = global.dynamic,
                .constant = constant,
                .set         = global.set,
                .binding     = global.binding,
                .attachment_index = global.attachment_index,
                .parts_start = global.parts_start,
                .parts_count = global.parts_count,
                .access      = global.access,
                .span        = global.span,
            });
        }
        foreach (part : checker.mesh_parts) program.mesh_parts.push(part);
        lowerer.function_map.tinit();
        lowerer.forms.tinit();
        lowerer.specializations.tinit();
        lowerer.pointers.tinit();
        lowerer.defers.tinit();
        lowerer.targets.tinit();
        lowerer.pending.tinit();
        foreach (&info : checker.functions) {
            uint mapped = 0;
            if (info.checked && !lowerer.has_pointer_params(info) && (!info.generic_instance || info.called)) {
                Symbol symbol = checker.symbols[info.symbol];
                String name = function_name(checker, info);
                mapped = program.add_function(name, checker.modules[symbol.module_id].name, info.result) + 1;
            }
            lowerer.function_map.push(mapped);
        }
        for (sz index = 0; index < lowerer.function_map.len(); index++) {
            uint mapped = lowerer.function_map[index];
            if (mapped != 0) lowerer.lower_function((uint)index, mapped - 1, 0);
        }
        for (sz index = 0; index < lowerer.specializations.len(); index++) {
            Specialization copy = lowerer.specializations[index];
            lowerer.lower_function(copy.function, copy.target, copy.forms_start);
        }
    };
    return program;
}

<* The name of a function in the IR: `Owner.name` for a method, and `name{Type, ...}` for an instance of a
   generic function. *>
fn String function_name(Checker* checker, FunctionInfo* info) {
    Symbol symbol = checker.symbols[info.symbol];
    SyntaxTree* tree = checker.tree(info.decl.file);
    Decl* decl = tree.decl(info.decl.decl);
    if (decl.owner == syntax::NO_TYPE && info.instance != check::POISON_TYPE) return checker.types.name(info.instance);
    if (decl.owner == syntax::NO_TYPE) return symbol.name;
    return checker.own(string::tformat("%s.%s", tree.text(tree.type(decl.owner).token), symbol.name));
}

<* Add a constant to the module. A LIST and its elements, which are in `Checker.constants`, are copied. *>
fn uint Lowerer.add_constant(&self, ConstValue value) {
    if (value.kind != LIST) return self.program.add_constant(value);
    uint start = (uint)self.program.constants.len();
    for (uint i = 0; i < value.list_count; i++) self.program.constants.push({});
    for (uint i = 0; i < value.list_count; i++) {
        ConstValue element = self.checker.constants[(sz)(value.list_start + i)];
        if (element.kind == LIST) element = self.program.constants[(sz)self.add_constant(element)];
        self.program.constants.set((sz)(start + i), element);
    }
    value.list_start = start;
    return self.program.add_constant(value);
}

fn Function* Lowerer.current(&self) => self.program.functions.get_ref((sz)self.function);

fn SyntaxTree* Lowerer.tree(&self) => self.checker.tree(self.file);

fn ExprFacts* Lowerer.facts(&self, ExprId id) => self.checker.facts(self.file, id);

fn ValueId Lowerer.emit(&self, Inst inst, uint[] args = {}) {
    if (self.info.no_contraction) {
        switch (inst.op) {
            case ADD:
            case SUB:
            case MUL:
            case DIV:
            case REM:
                inst.no_contraction = true;
            default:
                break;
        }
    }
    return self.current().emit(self.block, inst, args);
}

fn ItemId Lowerer.add_item(&self, Item item) => self.current().add_item(self.block, item);

fn bool Lowerer.has_pointer_params(&self, FunctionInfo* info) {
    foreach (&param : self.checker.params.array_view()[info.params_start:info.params_count]) {
        if (self.types.kind(param.type) == POINTER && param.role != TASK_PAYLOAD && param.role != RAY_DATA) {
            return true;
        }
    }
    return false;
}

<* Lower a function. `forms_start` is the index in `forms` of the form of its first pointer parameter. *>
fn void Lowerer.lower_function(&self, uint function, uint target, uint forms_start) {
    FactsRedirect saved = self.checker.use_facts(function);
    defer self.checker.restore_facts(saved);
    self.info = self.checker.functions[function];
    self.function = target;
    self.file = self.info.decl.file;
    Function* ir = self.current();
    Decl decl = *self.tree().decl(self.info.decl.decl);
    ir.span = self.tree().span(decl.name);
    ir.name_span = ir.span;
    ir.stage = self.info.stage;
    ir.local_size = self.info.local_size;
    ir.mesh_limits = self.info.mesh_limits;
    ir.mesh_index_count = self.info.mesh_index_count;
    ir.early_fragment_tests = self.info.early_fragment_tests;
    ir.depth_less = self.info.depth_less;
    foreach (io : self.checker.io_vars.array_view()[self.info.io_start:self.info.io_count]) ir.io.push(io);
    self.block = ir.body;
    self.terminated = false;
    self.pointers.clear();
    self.defers.clear();
    self.targets.clear();
    self.pending.clear();
    for (uint i = 0; i < self.info.locals_count; i++) {
        LocalInfo local = self.checker.locals[(sz)(self.info.locals_start + i)];
        ir.add_slot(local.name, local.is_compile_time ? check::VOID_TYPE : local.type, local.span);
        self.pointers.push({});
        if (local.global == 0 || local.is_param) continue;
        GlobalKind kind = self.program.globals[(sz)local.global - 1].kind;
        if (kind == RAY_PAYLOAD || kind == CALLABLE_DATA) {
            self.pointers.set(i, { .kind = GLOBAL, .type = local.type, .slot = (SlotId)(local.global - 1) });
        }
    }
    uint local = 0;
    uint form = forms_start;
    for (uint i = 0; i < self.info.params_count; i++) {
        ParamInfo param = self.checker.params[(sz)(self.info.params_start + i)];
        if (param.role == MESH_OUTPUT || param.role == TASK_PAYLOAD || param.role == RAY_DATA) {
            self.current().params.push({
                .name   = param.name,
                .type   = param.type,
                .role   = param.role,
                .global = param.global,
            });
            TypeId type = param.type;
            if (self.types.kind(type) == POINTER) type = self.types.get(type).element;
            self.pointers.set(local, { .kind = GLOBAL, .type = type, .slot = (SlotId)(param.global - 1) });
            local++;
            continue;
        }
        if (self.types.kind(param.type) == POINTER) {
            self.pointers.set(local, self.bind_pointer(self.forms[form], param.name));
            form++;
            local++;
            continue;
        }
        uint index = (uint)self.current().params.len();
        self.current().params.push({
            .name    = param.name,
            .type    = param.type,
            .role    = param.role,
        });
        if (param.name.len == 0) continue;
        Op op = self.info.stage == NONE ? Op.PARAM : Op.INPUT;
        ValueId value = self.emit({ .op = op, .type = param.type, .a = index });
        self.store_slot((SlotId)local, value);
        local++;
    }
    if (decl.flags.short_body) {
        self.current().span = self.checker.expr_span(self.file, decl.value);
        ValueId value = self.lower_expr(decl.value);
        self.add_item({ .kind = RETURN, .value = self.info.result == check::VOID_TYPE ? NO_VALUE : value });
        return;
    }
    if (self.info.far_exits) {
        self.exit_slot = self.temporary(check::UINT_TYPE);
        self.store_slot(self.exit_slot, self.uint_constant(0));
    }
    self.lower_stmt(decl.body);
    self.current().span = self.tree().span(decl.end - 1);
    if (!self.terminated && self.info.result == check::VOID_TYPE) self.add_item({ .kind = RETURN });
}

// --- Small helpers ---

fn ValueId Lowerer.constant(&self, TypeId type, ConstValue value) {
    TypeInfo* info = self.types.get(self.types.flat(type));
    if (value.kind == LIST) return self.emit({ .op = CONSTANT, .type = type, .a = self.add_constant(value) });
    if (info.kind == VECTOR) {
        ValueId scalar = self.constant(info.element, value);
        return self.emit({ .op = SPLAT, .type = type, .a = (uint)scalar });
    }
    return self.emit({ .op = CONSTANT, .type = type, .a = (uint)self.program.add_constant(value) });
}

fn ValueId Lowerer.uint_constant(&self, ulong value, TypeId type = check::UINT_TYPE) {
    return self.emit({ .op = CONSTANT, .type = type, .a = self.program.add_constant(check::int_value(value)) });
}

fn ValueId Lowerer.zero(&self, TypeId type) => self.emit({ .op = ZERO, .type = type });

fn void Lowerer.store_slot(&self, SlotId slot, ValueId value) {
    self.emit({ .op = STORE, .type = check::VOID_TYPE, .a = (uint)slot, .b = (uint)value });
}

fn ValueId Lowerer.load_slot(&self, SlotId slot) {
    return self.emit({ .op = LOAD, .type = self.current().slots[(sz)slot].type, .a = (uint)slot });
}

fn SlotId Lowerer.temporary(&self, TypeId type) => self.current().add_slot("", type);

fn ValueId Lowerer.binary(&self, Op op, TypeId type, ValueId a, ValueId b) {
    return self.emit({ .op = op, .type = type, .a = (uint)a, .b = (uint)b });
}

<* The type that a conversion works on: the backing type of a typedef, an enum, a constdef, or a bitstruct. *>
fn TypeId Lowerer.base(&self, TypeId type) => self.checker.cast_base(type);

fn uint lowest_bit(ulong value) => value == 0 ? 0 : (uint)(value & (~value + 1));

fn uint min_align(uint align, ulong offset) {
    uint low = lowest_bit(offset);
    return low == 0 || low >= align ? align : low;
}

<* `value`, which has the type `from`, converted to `to`. A scalar becomes a vector with the value in each
   component. *>
fn ValueId Lowerer.convert(&self, ValueId value, TypeId from, TypeId to) {
    if (value == NO_VALUE || from == to || to == check::VOID_TYPE || to == check::POISON_TYPE) return value;
    TypeId from_base = self.base(from);
    TypeId to_base = self.base(to);
    if (from_base == to_base) return value;
    TypeInfo* target = self.types.get(to_base);
    TypeKind source_kind = self.types.kind(from_base);
    if (target.kind == VECTOR && source_kind != VECTOR && source_kind != ARRAY) {
        ValueId scalar = self.convert(value, from, target.element);
        return self.emit({ .op = SPLAT, .type = to, .a = (uint)scalar });
    }
    return self.emit({ .op = CONVERT, .type = to, .a = (uint)value });
}

<* A value of `type` used as a condition, as a bool: an integer is true when it is not 0. *>
fn ValueId Lowerer.condition(&self, ExprId id) {
    ValueId value = self.lower_expr(id);
    TypeId type = self.facts(id).target;
    if (self.base(type) == check::BOOL_TYPE) return value;
    return self.binary(
        op:   NE,
        type: check::BOOL_TYPE,
        a:    value,
        b:    self.zero(type),
    );
}

// --- Statements ---

fn void Lowerer.lower_stmt(&self, StmtId id) {
    if (id == syntax::NO_STMT || self.terminated) return;
    SyntaxTree* tree = self.tree();
    Stmt stmt = *tree.stmt(id);
    if (stmt.kind != BLOCK) self.current().span = tree.span(stmt.token);
    switch (stmt.kind) {
        case BLOCK:
            sz mark = self.defers.len();
            foreach (child : tree.ids(stmt.list)) self.lower_stmt((StmtId)child);
            self.end_scope(mark);
        case EXPR:
            self.lower_expr(stmt.a);
        case LOCAL:
            self.lower_local(id, stmt);
        case IF:
            ValueId condition = self.condition(stmt.a);
            Function* ir = self.current();
            BlockId then_block = ir.add_block();
            BlockId else_block = stmt.other != syntax::NO_STMT ? ir.add_block() : NO_BLOCK;
            self.add_item({ .kind = IF, .value = condition, .first = then_block, .second = else_block });
            self.lower_in(then_block, stmt.body);
            if (else_block != NO_BLOCK) self.lower_in(else_block, stmt.other);
        case WHILE:
            self.lower_loop(
                condition: stmt.a,
                body:      stmt.body,
                steps:     {},
                at_end:    false,
                label:     stmt.label,
            );
        case DO_WHILE:
            self.lower_loop(
                condition: stmt.a,
                body:      stmt.body,
                steps:     {},
                at_end:    true,
                label:     stmt.label,
            );
        case FOR:
            foreach (init : tree.ids(stmt.list)) self.lower_stmt((StmtId)init);
            self.lower_loop(
                condition: stmt.a,
                body:      stmt.body,
                steps:     tree.ids(stmt.steps),
                at_end:    false,
                label:     stmt.label,
            );
        case FOREACH:
            self.lower_foreach(id, stmt);
        case SWITCH:
            self.lower_switch(stmt);
        case DEFER:
            self.defers.push(stmt.body);
        case CT_IF:
            StmtId branch = self.checker.ct_branch(self.file, id);
            if (branch != syntax::NO_STMT) {
                foreach (child : tree.ids(tree.stmt(branch).list)) self.lower_stmt((StmtId)child);
            }
        case RETURN:
            ValueId value = stmt.a != syntax::NO_EXPR ? self.lower_expr(stmt.a) : NO_VALUE;
            self.run_defers(0);
            self.add_item({ .kind = RETURN, .value = value });
            self.terminated = true;
        case BREAK:
        case CONTINUE:
            self.lower_exit(stmt);
        default:
            break;
    }
}

<* Lower the deferred statements from `mark` on, the last one first. *>
fn void Lowerer.run_defers(&self, sz mark) {
    for (sz i = self.defers.len(); i > mark; i--) self.lower_stmt(self.defers[i - 1]);
}

<* End a scope: run its deferred statements when the end is reachable, and forget them. *>
fn void Lowerer.end_scope(&self, sz mark) {
    if (!self.terminated) self.run_defers(mark);
    self.defers.size = mark;
}

<* Lower a statement into another block, then continue in the current one. *>
fn void Lowerer.lower_in(&self, BlockId block, StmtId id) {
    BlockId saved = self.block;
    self.block = block;
    self.terminated = false;
    sz mark = self.defers.len();
    self.lower_stmt(id);
    self.end_scope(mark);
    self.block = saved;
    self.terminated = false;
}

fn void Lowerer.lower_local(&self, StmtId id, Stmt stmt) {
    uint first = self.checker.file_facts(self.file).stmt_locals[(sz)id] - self.info.locals_start;
    uint count = 1 + stmt.steps.count;
    for (uint i = 0; i < count; i++) {
        SlotId slot = (SlotId)(first + i);
        LocalInfo* local = self.checker.locals.get_ref((sz)(self.info.locals_start + first + i));
        if (local.is_compile_time || local.noinit) continue;
        TypeId type = self.current().slots[(sz)slot].type;
        if (self.types.kind(type) == POINTER) {
            Place target = self.place(stmt.a);
            self.fix_address(&target);
            self.pointers.set((sz)slot, target);
            continue;
        }
        if (self.types.kind(type) == RAY_QUERY) continue;
        ValueId value = i == 0 && stmt.a != syntax::NO_EXPR ? self.lower_expr(stmt.a) : self.zero(type);
        if (self.pointers[(sz)slot].kind == GLOBAL) {
            Place place = self.pointers[(sz)slot];
            self.write(&place, value);
            continue;
        }
        self.store_slot(slot, value);
    }
}

<* Lower a loop. `condition` is tested before each pass, or after it when `at_end` is true. *>
fn void Lowerer.lower_loop(&self, ExprId condition, StmtId body, uint[] steps, bool at_end, TokenIndex label) {
    Function* ir = self.current();
    BlockId condition_block = ir.add_block();
    BlockId body_block = ir.add_block();
    BlockId continue_block = ir.add_block();
    ItemId item = self.add_item({
        .kind = LOOP,
        .first = condition_block,
        .second = body_block,
        .third = continue_block,
    });
    BlockId saved = self.block;
    ValueId test = NO_VALUE;
    ValueId back = NO_VALUE;
    if (!at_end && condition != syntax::NO_EXPR) {
        ir.item(item).span = self.checker.expr_span(self.file, condition);
        self.block = condition_block;
        test = self.condition(condition);
    }
    self.enter_target(label, true);
    self.lower_in(body_block, body);
    self.block = continue_block;
    self.terminated = false;
    foreach (step : steps) self.lower_expr((ExprId)step);
    if (at_end) back = self.condition(condition);
    Item* loop = self.current().item(item);
    loop.value = test;
    loop.back = back;
    self.block = saved;
    self.terminated = false;
    self.leave_target();
}

// --- Expressions ---

<* The value of an expression after its implicit conversion. *>
fn ValueId Lowerer.lower_expr(&self, ExprId id) {
    ExprFacts facts = *self.facts(id);
    ConstValue* value = self.checker.constant_of(self.file, id);
    if (value && facts.target != check::VOID_TYPE) {
        return self.constant(facts.target, self.checker.convert_value(*value, facts.type, facts.target));
    }
    ValueId result = self.lower_value(id, facts);
    return self.convert(result, facts.type, facts.target);
}

<* The value of an expression before its implicit conversion. *>
fn ValueId Lowerer.lower_value(&self, ExprId id, ExprFacts facts) {
    Expr expr = *self.tree().expr(id);
    switch (expr.kind) {
        case PAREN:
            return self.lower_expr(expr.a);
        case NAME:
        case MEMBER:
        case INDEX:
            if (facts.operation == ARRAY_LENGTH) {
                Place buffer = self.place(expr.a);
                Inst length = { .op = ARRAY_LENGTH, .type = facts.type, .a = (uint)buffer.slot };
                return self.emit(length, buffer.path[:buffer.path_count]);
            }
            if (self.types.kind(facts.type) == RESOURCE) return self.lower_resource(id);
            if (facts.ref == BIT_FIELD) return self.lower_bit_field(expr, facts);
            Place place = self.place(id);
            return self.read(&place);
        case UNARY:
            return self.lower_unary(id, expr, facts);
        case POSTFIX:
            return self.increment(expr.a, expr.op, false);
        case BINARY:
            return self.lower_binary(expr, facts);
        case ASSIGN:
            return self.lower_assign(expr);
        case TERNARY:
            SlotId slot = self.temporary(facts.type);
            ValueId condition = self.condition(expr.a);
            Function* ir = self.current();
            BlockId then_block = ir.add_block();
            BlockId else_block = ir.add_block();
            self.add_item({ .kind = IF, .value = condition, .first = then_block, .second = else_block });
            BlockId saved = self.block;
            self.block = then_block;
            self.store_slot(slot, self.lower_expr(expr.b));
            self.block = else_block;
            self.store_slot(slot, self.lower_expr(expr.c));
            self.block = saved;
            return self.load_slot(slot);
        case CALL:
            return self.lower_call(id, expr, facts);
        case CAST:
            ValueId value = self.lower_expr(expr.a);
            if (facts.type == check::VOID_TYPE) return NO_VALUE;
            return self.convert(value, self.facts(expr.a).target, facts.type);
        case INIT_LIST:
            return self.lower_init_list(expr, facts.type);
        default:
            unreachable("the checker accepted an expression that the lowering does not know");
    }
}


fn ValueId Lowerer.lower_unary(&self, ExprId id, Expr expr, ExprFacts facts) {
    switch (expr.op) {
        case PLUS_PLUS:
        case MINUS_MINUS:
            return self.increment(expr.a, expr.op, true);
        case BANG:
            return self.emit({ .op = NOT, .type = check::BOOL_TYPE, .a = (uint)self.condition(expr.a) });
        case STAR:
            Place place = self.place(id);
            return self.read(&place);
        case MINUS:
            return self.emit({ .op = NEG, .type = facts.type, .a = (uint)self.lower_expr(expr.a) });
        case TILDE:
            return self.emit({ .op = BIT_NOT, .type = facts.type, .a = (uint)self.lower_expr(expr.a) });
        default:
            return self.lower_expr(expr.a);
    }
}

<* `++` or `--` on the place of `operand`. The result is the new value, or the old one for a postfix operator. *>
fn ValueId Lowerer.increment(&self, ExprId operand, TokenKind op, bool prefix) {
    TypeId type = self.facts(operand).type;
    Place place = self.place(operand);
    self.fix_address(&place);
    ValueId old = self.read(&place);
    ValueId one = self.constant(type, self.checker.convert_value(check::int_value(1), check::INT_TYPE, type));
    ValueId value = self.binary(
        op:   op == PLUS_PLUS ? Op.ADD : Op.SUB,
        type: type,
        a:    old,
        b:    one,
    );
    self.write(&place, value);
    return prefix ? value : old;
}

fn Op binary_op(TokenKind kind) {
    switch (kind) {
        case PLUS: case PLUS_ASSIGN: return ADD;
        case MINUS: case MINUS_ASSIGN: return SUB;
        case STAR: case STAR_ASSIGN: return MUL;
        case SLASH: case SLASH_ASSIGN: return DIV;
        case PERCENT: case PERCENT_ASSIGN: return REM;
        case AMP: case AMP_ASSIGN: return BIT_AND;
        case BAR: case BAR_ASSIGN: return BIT_OR;
        case CARET: case CARET_ASSIGN: return BIT_XOR;
        case SHL: case SHL_ASSIGN: return SHL;
        case SHR: case SHR_ASSIGN: return SHR;
        case EQUAL: return EQ;
        case NOT_EQUAL: return NE;
        case LESS: return LT;
        case LESS_EQUAL: return LE;
        case GREATER: return GT;
        case GREATER_EQUAL: return GE;
        default: return NONE;
    }
}

<* `value` as an operand of an operation on `type`: a scalar becomes a vector when `type` is one. *>
fn ValueId Lowerer.widen(&self, ValueId value, TypeId type) {
    TypeInfo* target = self.types.get(self.base(type));
    if (target.kind != VECTOR) return value;
    TypeId value_type = self.current().type_of(value);
    TypeInfo* source = self.types.get(self.base(value_type));
    if (source.kind == VECTOR || source.kind == MATRIX) return value;
    TypeId vector = self.types.vector(self.base(value_type), target.length);
    return self.emit({ .op = SPLAT, .type = vector, .a = (uint)value });
}

fn ValueId Lowerer.lower_binary(&self, Expr expr, ExprFacts facts) {
    if (expr.op == AND || expr.op == OR) return self.short_circuit(expr);
    ValueId left = self.lower_expr(expr.a);
    ValueId right = self.lower_expr(expr.b);
    Op op = binary_op(expr.op);
    if (op >= EQ && op <= GE) return self.binary(
        op:   op,
        type: check::BOOL_TYPE,
        a:    left,
        b:    right,
    );
    return self.binary(
        op:   op,
        type: facts.type,
        a:    self.widen(left, facts.type),
        b:    self.widen(right, facts.type),
    );
}

<* `a && b` or `a || b`: `b` is evaluated only when it decides the result. *>
fn ValueId Lowerer.short_circuit(&self, Expr expr) {
    SlotId slot = self.temporary(check::BOOL_TYPE);
    ValueId left = self.condition(expr.a);
    self.store_slot(slot, left);
    ValueId test = expr.op == AND ? left : self.emit({ .op = NOT, .type = check::BOOL_TYPE, .a = (uint)left });
    BlockId then_block = self.current().add_block();
    self.add_item({ .kind = IF, .value = test, .first = then_block });
    BlockId saved = self.block;
    self.block = then_block;
    self.store_slot(slot, self.condition(expr.b));
    self.block = saved;
    return self.load_slot(slot);
}

fn ValueId Lowerer.lower_assign(&self, Expr expr) {
    Place place = self.place(expr.a);
    self.fix_address(&place);
    if (expr.op == ASSIGN) {
        ValueId value = self.lower_expr(expr.b);
        self.write(&place, value);
        return value;
    }
    TypeId type = self.facts(expr.a).type;
    ValueId old = self.read(&place);
    ValueId right = self.widen(self.lower_expr(expr.b), type);
    ValueId value = self.binary(
        op:   binary_op(expr.op),
        type: type,
        a:    old,
        b:    right,
    );
    self.write(&place, value);
    return value;
}

fn ValueId Lowerer.lower_init_list(&self, Expr expr, TypeId type) {
    SyntaxTree* tree = self.tree();
    TypeId flat = self.types.flat(type);
    TypeInfo info = *self.types.get(flat);
    uint[] elements = tree.ids(expr.list);
    if (elements.len == 0) return self.zero(type);
    if (info.kind == MATRIX) return self.lower_matrix_init(elements, type);
    if (info.kind == BITSTRUCT) return self.lower_bitstruct_init(elements, type);
    if (self.needs_stores(elements)) return self.lower_designated_list(elements, type);
    uint count = info.kind == STRUCT ? (uint)info.members.len : info.length;
    List{uint} parts;
    parts.tinit();
    for (uint i = 0; i < count; i++) parts.push((uint)NO_VALUE);
    foreach (position, element : elements) {
        Expr item = *tree.expr((ExprId)element);
        if (item.kind == DESIGNATOR) {
            uint member = self.facts((ExprId)element).index;
            parts.set(member, (uint)self.lower_expr(item.a));
        } else {
            parts.set(position, (uint)self.lower_expr((ExprId)element));
        }
    }
    for (uint i = 0; i < count; i++) {
        if (parts[i] != (uint)NO_VALUE) continue;
        TypeId part_type = info.kind == STRUCT ? self.types.members_of(flat)[i].type : info.element;
        parts.set(i, (uint)self.zero(part_type));
    }
    return self.emit({ .op = CONSTRUCT, .type = type }, parts.array_view());
}

<* True when a list of designators names an index or a part of a member. Such a list is lowered with one
   store for each element. *>
fn bool Lowerer.needs_stores(&self, uint[] elements) {
    SyntaxTree* tree = self.tree();
    foreach (element : elements) {
        Expr item = *tree.expr((ExprId)element);
        if (item.kind == INDEX_DESIGNATOR) return true;
        if (item.kind == DESIGNATOR && check::is_designator(tree, item.a)) return true;
    }
    return false;
}

<* A list of designators: a zero value in a temporary, then one store for each element, in order, so that a
   later element overwrites part of an earlier one, as in C3. *>
fn ValueId Lowerer.lower_designated_list(&self, uint[] elements, TypeId type) {
    SlotId slot = self.temporary(type);
    self.store_slot(slot, self.zero(type));
    foreach (element : elements) self.lower_designator({ .kind = SLOT, .type = type, .slot = slot }, (ExprId)element);
    return self.load_slot(slot);
}

fn void Lowerer.lower_designator(&self, Place place, ExprId id) {
    Expr item = *self.tree().expr(id);
    TypeId flat = self.types.flat(place.type);
    if (item.kind == DESIGNATOR) {
        uint member = self.facts(id).index;
        Place part = self.part_place(
            base:     place,
            type:     self.types.members_of(flat)[member].type,
            index:    self.uint_constant(member),
            constant: member,
            offset:   0,
        );
        self.lower_designator_value(part, item.a);
        return;
    }
    TypeId element = self.types.get(flat).element;
    long first = (long)self.checker.constant_of(self.file, item.a).integer;
    long last = item.c != syntax::NO_EXPR ? (long)self.checker.constant_of(self.file, item.c).integer : first;
    ValueId value = NO_VALUE;
    for (long index = first; index <= last; index++) {
        Place part = self.part_place(
            base:     place,
            type:     element,
            index:    self.uint_constant((ulong)index),
            constant: index,
            offset:   0,
        );
        if (item.c == syntax::NO_EXPR) {
            self.lower_designator_value(part, item.b);
            continue;
        }
        if (value == NO_VALUE) value = self.lower_expr(item.b);
        self.write(&part, value);
    }
}

fn void Lowerer.lower_designator_value(&self, Place part, ExprId value) {
    if (check::is_designator(self.tree(), value)) {
        self.lower_designator(part, value);
        return;
    }
    ValueId result = self.lower_expr(value);
    self.write(&part, result);
}

// --- Calls ---

fn ValueId Lowerer.lower_call(&self, ExprId id, Expr expr, ExprFacts facts) {
    SyntaxTree* tree = self.tree();
    uint[] args = tree.ids(expr.list);
    switch (facts.operation) {
        case CALL:
            return self.lower_function_call(expr, facts);
        case GPU_LOAD:
            Place place = self.place(id);
            return self.read(&place);
        case GPU_STORE:
            Expr callee = *tree.expr(expr.a);
            ValueId pointer = self.lower_expr(callee.a);
            ValueId value = self.lower_expr(self.checker.arg_value(self.file, (ExprId)args[0]));
            TypeId pointee = self.types.args_of(self.facts(callee.a).type)[0];
            self.note_gpu_use(pointee, false);
            uint align = self.types.get(pointee).alignment;
            self.emit({ .op = GPU_STORE, .type = check::VOID_TYPE, .a = (uint)pointer, .b = (uint)value, .c = align });
            return NO_VALUE;
        case GPU_OFFSET:
            Expr callee = *tree.expr(expr.a);
            ValueId pointer = self.lower_expr(callee.a);
            ValueId index = self.lower_expr(self.checker.arg_value(self.file, (ExprId)args[0]));
            TypeId pointee = self.types.args_of(self.facts(callee.a).type)[0];
            ValueId address = self.element_address(pointer, index, self.types.get(pointee).size);
            return self.emit({ .op = CONVERT, .type = facts.type, .a = (uint)address });
        case GPU_TO_CONST:
            Expr callee = *tree.expr(expr.a);
            return self.emit({ .op = CONVERT, .type = facts.type, .a = (uint)self.lower_expr(callee.a) });
        case ATOMIC:
            return self.lower_atomic(args, AtomicKind::from_ordinal(facts.index), facts.type);
        case ATOMIC_METHOD:
            return self.lower_atomic_method(expr, facts);
        case BARRIER:
            self.emit({ .op = BARRIER, .type = check::VOID_TYPE, .a = facts.function, .b = facts.index });
            return NO_VALUE;
        case DISCARD:
            self.emit({ .op = DISCARD, .type = check::VOID_TYPE });
            return NO_VALUE;
        case DEMOTE:
            self.emit({ .op = DEMOTE, .type = check::VOID_TYPE });
            return NO_VALUE;
        case IS_HELPER_INVOCATION:
            return self.emit({ .op = IS_HELPER_INVOCATION, .type = check::BOOL_TYPE });
        case UNIFORM_VALUE:
            return self.emit({ .op = UNIFORM, .type = facts.type, .a = (uint)self.lower_expr((ExprId)args[0]) });
        case MESH_OUTPUTS:
        case EMIT_MESH_TASKS:
            uint[3] counts;
            foreach (i, arg : args) counts[i] = (uint)self.lower_expr(self.checker.arg_value(self.file, (ExprId)arg));
            Op op = facts.operation == MESH_OUTPUTS ? Op.MESH_OUTPUTS : Op.EMIT_MESH_TASKS;
            self.emit({ .op = op, .type = check::VOID_TYPE, .a = counts[0], .b = counts[1], .c = counts[2] });
            return NO_VALUE;
        case RESOURCE_METHOD:
            return self.lower_resource_method(expr, facts);
        case RAY_QUERY_METHOD:
            return self.lower_ray_query_method(expr, facts);
        case RAY_FUNCTION:
            return self.lower_ray_function(expr, facts);
        case MATH:
            return self.lower_math(expr, facts);
        case DERIVATIVE:
            ValueId value = self.lower_expr(self.checker.arg_value(self.file, (ExprId)args[0]));
            return self.emit({ .op = DERIVATIVE, .type = facts.type, .a = (uint)value, .b = facts.index });
        case SUBGROUP:
            List{uint} values;
            values.tinit();
            foreach (arg : args) values.push((uint)self.lower_expr(self.checker.arg_value(self.file, (ExprId)arg)));
            Inst subgroup = { .op = SUBGROUP, .type = facts.type, .a = facts.index & 0xff, .b = facts.index >> 8 };
            return self.emit(subgroup, values.array_view());
        default:
            unreachable("the checker accepted a call that the lowering does not know");
    }
}

<* An atomic operation (language, section 16.3). On GPU memory and on a workgroup variable it is an atomic
   instruction. Other memory is visible to one invocation only, so a plain read and write give the same
   result; Vulkan does not accept an atomic instruction there. *>
fn ValueId Lowerer.lower_atomic(&self, uint[] args, AtomicKind kind, TypeId result) {
    Place place = self.place((ExprId)args[0]);
    uint count = kind == COMPARE_EXCHANGE ? 2 : kind == LOAD ? 0 : 1;
    uint[2] values;
    for (uint i = 0; i < count; i++) values[i] = (uint)self.lower_expr((ExprId)args[i + 1]);
    return self.atomic_on_place(&place, kind, values[:count], result);
}

<* A method of `Atomic{Type}` (language, section 17.3): the atomic operation on its member `data`. A
   compare-exchange compares with `*expected`, and stores the old value there when they differ; its result is
   true when they are equal. *>
fn ValueId Lowerer.lower_atomic_method(&self, Expr expr, ExprFacts facts) {
    SyntaxTree* tree = self.tree();
    Place base = self.place(tree.expr(expr.a).a);
    TypeId value = self.types.get(base.type).element;
    Place data = self.part_place(
        base:     base,
        type:     value,
        index:    self.uint_constant(0),
        constant: 0,
        offset:   0,
    );
    AtomicKind kind = AtomicKind::from_ordinal(facts.index);
    uint[] args = tree.ids(expr.list);
    if (kind == COMPARE_EXCHANGE) {
        Place expected = self.place((ExprId)args[0]);
        ValueId compare = self.read(&expected);
        uint[2] values = { (uint)compare, (uint)self.lower_expr((ExprId)args[1]) };
        ValueId old = self.atomic_on_place(&data, kind, values[..], value);
        ValueId equal = self.binary(
            op:   EQ,
            type: check::BOOL_TYPE,
            a:    old,
            b:    compare,
        );
        ValueId failed = self.emit({ .op = NOT, .type = check::BOOL_TYPE, .a = (uint)equal });
        self.write_if(&expected, failed, old);
        return equal;
    }
    uint[1] values;
    uint count = kind == LOAD ? 0 : 1;
    if (count == 1) values[0] = (uint)self.lower_expr((ExprId)args[0]);
    return self.atomic_on_place(&data, kind, values[:count], facts.type);
}

<* The atomic operation `kind` on `place`, with the values `values` and the result type `result`: an atomic
   instruction for GPU memory, a workgroup variable, and the task payload, and plain reads and writes for
   memory of one invocation (language, section 16.3). *>
fn ValueId Lowerer.atomic_on_place(&self, Place* place_ref, AtomicKind kind, uint[] values, TypeId result) {
    Place place = *place_ref;
    self.fix_address(&place);
    uint count = (uint)values.len;
    if (place.kind == GPU) {
        Inst inst = { .op = GPU_ATOMIC, .type = result, .a = (uint)place.address, .b = (uint)kind.ordinal };
        return self.emit(inst, values[:count]);
    }
    GlobalKind global_kind = place.kind == GLOBAL ? self.program.globals[(sz)place.slot].kind : TLOCAL;
    if (global_kind == WORKGROUP || global_kind == TASK_PAYLOAD || global_kind == STORAGE_BUFFER) {
        List{uint} operands;
        operands.tinit();
        foreach (step : place.path[:place.path_count]) operands.push(step);
        foreach (value : values[:count]) operands.push(value);
        Inst inst = {
            .op = GLOBAL_ATOMIC,
            .type = result,
            .a = (uint)place.slot,
            .b = (uint)kind.ordinal,
            .c = place.path_count,
        };
        return self.emit(inst, operands.array_view());
    }
    ValueId old = self.read(&place);
    ValueId value = count > 0 ? (ValueId)values[0] : NO_VALUE;
    switch (kind) {
        case ADD:
        case SUB:
        case AND:
        case OR:
        case XOR:
            ValueId changed = self.binary(
                op:   plain_atomic_op(kind),
                type: place.type,
                a:    old,
                b:    value,
            );
            self.write(&place, changed);
        case MIN:
        case MAX:
            ValueId better = self.binary(
                op:   kind == MIN ? Op.LT : Op.GT,
                type: check::BOOL_TYPE,
                a:    value,
                b:    old,
            );
            self.write_if(&place, better, value);
        case COMPARE_EXCHANGE:
            ValueId equal = self.binary(
                op:   EQ,
                type: check::BOOL_TYPE,
                a:    old,
                b:    value,
            );
            self.write_if(&place, equal, (ValueId)values[1]);
        case EXCHANGE:
        case STORE:
            self.write(&place, value);
        case LOAD:
            break;
    }
    return kind == STORE ? NO_VALUE : old;
}

fn Op plain_atomic_op(AtomicKind kind) {
    switch (kind) {
        case ADD: return ADD;
        case SUB: return SUB;
        case AND: return BIT_AND;
        case OR: return BIT_OR;
        default: return BIT_XOR;
    }
}

<* Write `value` to `place` when `condition` is true. *>
fn void Lowerer.write_if(&self, Place* place, ValueId condition, ValueId value) {
    BlockId then_block = self.current().add_block();
    self.add_item({ .kind = IF, .value = condition, .first = then_block });
    BlockId saved = self.block;
    self.block = then_block;
    self.write(place, value);
    self.block = saved;
}

fn ValueId Lowerer.lower_function_call(&self, Expr expr, ExprFacts facts) {
    SyntaxTree* tree = self.tree();
    FunctionInfo callee = self.checker.functions[facts.function];
    List{uint} values;
    values.tinit();
    List{Place} places;
    places.tinit();
    for (uint i = 0; i < callee.params_count; i++) {
        values.push((uint)NO_VALUE);
        places.push({});
    }
    uint first_param = facts.index;
    if (first_param == 1) {
        ExprId receiver = tree.expr(expr.a).a;
        if (self.types.kind(self.checker.params[(sz)callee.params_start].type) == POINTER) {
            places.set(0, self.receiver_place(receiver));
            values.set(0, 1);
        } else if (self.types.kind(self.facts(receiver).type) == POINTER) {
            Place target = self.place(receiver);
            values.set(0, (uint)self.read(&target));
        } else {
            values.set(0, (uint)self.lower_expr(receiver));
        }
    }
    foreach (position, arg : tree.ids(expr.list)) {
        Expr item = *tree.expr((ExprId)arg);
        sz param = (item.kind == NAMED_ARG ? (sz)self.facts((ExprId)arg).index : (sz)position) + first_param;
        ExprId value = item.kind == NAMED_ARG ? item.a : (ExprId)arg;
        if (self.types.kind(self.checker.params[(sz)callee.params_start + param].type) == POINTER) {
            Place target = self.place(value);
            self.fix_address(&target);
            places.set(param, target);
            values.set(param, 1);
        } else {
            values.set(param, (uint)self.lower_expr(value));
        }
    }
    for (uint i = 0; i < callee.params_count; i++) {
        if (values[i] != (uint)NO_VALUE) continue;
        ParamInfo param = self.checker.params[(sz)(callee.params_start + i)];
        uint saved = self.file;
        self.file = callee.decl.file;
        FactsRedirect saved_facts = self.checker.use_facts(facts.function);
        values.set(i, (uint)self.lower_expr(param.default_value));
        self.checker.restore_facts(saved_facts);
        self.file = saved;
    }
    if (!self.has_pointer_params(&callee)) {
        uint target = self.function_map[(sz)facts.function] - 1;
        return self.emit({ .op = CALL, .type = callee.result, .a = target }, values.array_view());
    }
    List{uint} args;
    args.tinit();
    List{PointerForm} forms;
    forms.tinit();
    for (uint i = 0; i < callee.params_count; i++) {
        if (self.types.kind(self.checker.params[(sz)(callee.params_start + i)].type) != POINTER) {
            args.push(values[i]);
            continue;
        }
        forms.push(self.pointer_form(places[i], &args));
    }
    uint target = self.specialize(facts.function, forms.array_view());
    return self.emit({ .op = CALL, .type = callee.result, .a = target }, args.array_view());
}

<* The place that a method with `&self` receives: the receiver itself, the target of a receiver that is a
   pointer, or a temporary copy of a receiver that is a value only, as in C3 (`make().change()`). *>
fn Place Lowerer.receiver_place(&self, ExprId receiver) {
    Place target = self.place(receiver);
    self.fix_address(&target);
    if (target.kind != VALUE && target.swizzle == 0) return target;
    ValueId value = self.read(&target);
    SlotId copy = self.temporary(self.current().type_of(value));
    self.store_slot(copy, value);
    return { .kind = SLOT, .type = self.current().type_of(value), .slot = copy };
}

<* The form of a pointer argument with the target `place`. The values that the copy receives for it go to
   `args`: the address, the slot, and the indexes of the path that are not constants. *>
fn PointerForm Lowerer.pointer_form(&self, Place place, List{uint}* args) {
    assert(place.swizzle == 0, "the checker accepted the address of a swizzle");
    PointerForm form = { .kind = place.kind, .type = place.type, .path_count = place.path_count };
    switch (place.kind) {
        case GPU:
            form.align = place.align;
            args.push((uint)place.address);
        case GLOBAL:
            form.global = (uint)place.slot;
        case SLOT:
            form.root = self.current().slots[(sz)place.slot].type;
            args.push((uint)self.emit({ .op = SLOT_POINTER, .type = form.root, .a = (uint)place.slot }));
        case VALUE:
            unreachable("the checker accepted the address of a value");
    }
    for (uint i = 0; i < place.path_count; i++) {
        Inst* step = self.current().inst((ValueId)place.path[i]);
        if (step.op == CONSTANT) {
            form.steps[i] = (long)self.program.constants[(sz)step.a].integer;
        } else {
            form.steps[i] = -1;
            args.push(place.path[i]);
        }
    }
    return form;
}

fn bool same_form(PointerForm a, PointerForm b) {
    if (a.kind != b.kind || a.type != b.type || a.root != b.root || a.global != b.global) return false;
    if (a.align != b.align || a.path_count != b.path_count) return false;
    return a.steps[:a.path_count] == b.steps[:b.path_count];
}

<* The IR function for `function` with pointer parameters of the forms `forms`. A new one is lowered after the
   functions that the checker found. *>
fn uint Lowerer.specialize(&self, uint function, PointerForm[] forms) {
    foreach (copy : self.specializations) {
        if (copy.function != function || copy.forms_count != forms.len) continue;
        bool same = true;
        foreach (index, form : forms) {
            if (!same_form(self.forms[(sz)copy.forms_start + index], form)) same = false;
        }
        if (same) return copy.target;
    }
    FunctionInfo info = self.checker.functions[function];
    Symbol symbol = self.checker.symbols[info.symbol];
    String module_name = self.checker.modules[symbol.module_id].name;
    uint target = self.program.add_function(function_name(self.checker, &info), module_name, info.result);
    uint start = (uint)self.forms.len();
    foreach (form : forms) self.forms.push(form);
    self.specializations.push({
        .function    = function,
        .target      = target,
        .forms_start = start,
        .forms_count = (uint)forms.len,
    });
    return target;
}

<* The target of a pointer parameter with the form `form`, made from the parameters of this copy. *>
fn Place Lowerer.bind_pointer(&self, PointerForm form, String name) {
    Function* ir = self.current();
    Place place = { .kind = form.kind, .type = form.type, .path_count = form.path_count };
    switch (form.kind) {
        case GPU:
            uint index = (uint)ir.params.len();
            ir.params.push({ .name = name, .type = check::ULONG_TYPE });
            place.address = self.emit({ .op = PARAM, .type = check::ULONG_TYPE, .a = index });
            place.align = form.align;
        case GLOBAL:
            place.slot = (SlotId)form.global;
        case SLOT:
            uint index = (uint)ir.params.len();
            ir.params.push({ .name = name, .type = form.root, .by_pointer = true });
            place.slot = ir.add_slot(name, form.root);
            ir.slots.get_ref((sz)place.slot).pointer_param = index + 1;
        case VALUE:
            unreachable("a pointer form names a value");
    }
    for (uint i = 0; i < form.path_count; i++) {
        if (form.steps[i] >= 0) {
            place.path[i] = (uint)self.uint_constant((ulong)form.steps[i]);
            continue;
        }
        uint index = (uint)ir.params.len();
        ir.params.push({ .name = "index", .type = check::UINT_TYPE });
        place.path[i] = (uint)self.emit({ .op = PARAM, .type = check::UINT_TYPE, .a = index });
    }
    return place;
}

// --- Places ---

<* True when the expression `id` is a `GpuConstPtr`. *>
fn bool Lowerer.is_read_only(&self, ExprId id) => self.types.get(self.types.flat(self.facts(id).type)).is_read_only;

<* The address of element `index` of an array at `pointer`, as a 64-bit value. *>
fn ValueId Lowerer.element_address(&self, ValueId pointer, ValueId index, uint stride) {
    ValueId wide = self.emit({ .op = CONVERT, .type = check::ULONG_TYPE, .a = (uint)index });
    ValueId bytes = self.binary(
        op:   MUL,
        type: check::ULONG_TYPE,
        a:    wide,
        b:    self.uint_constant(stride, check::ULONG_TYPE),
    );
    return self.binary(
        op:   ADD,
        type: check::ULONG_TYPE,
        a:    pointer,
        b:    bytes,
    );
}

<* Add the constant offset of a GPU place to its address, so that a read and a write use one address. *>
fn void Lowerer.fix_address(&self, Place* place) {
    if (place.kind != GPU || place.offset == 0) return;
    place.address = self.binary(
        op:   ADD,
        type: check::ULONG_TYPE,
        a:    place.address,
        b:    self.uint_constant(place.offset, check::ULONG_TYPE),
    );
    place.offset = 0;
}

fn Place Lowerer.place(&self, ExprId id) {
    Expr expr = *self.tree().expr(id);
    ExprFacts facts = *self.facts(id);
    switch (expr.kind) {
        case PAREN:
            return self.place(expr.a);
        case NAME:
            if (facts.ref == GLOBAL) {
                self.note_buffer_use(facts.index);
                return { .kind = GLOBAL, .type = facts.type, .slot = (SlotId)facts.index };
            }
            if (facts.ref != LOCAL) break;
            uint local = facts.index - self.info.locals_start;
            if (self.types.kind(facts.type) == POINTER || self.pointers[(sz)local].kind == GLOBAL) {
                return self.pointers[(sz)local];
            }
            return { .kind = SLOT, .type = facts.type, .slot = (SlotId)(facts.index - self.info.locals_start) };
        case MEMBER:
            Place base = self.place(expr.a);
            if (facts.ref == SWIZZLE) return self.swizzle_place(base, facts.index);
            if (facts.ref == BIT_FIELD) {
                base.bits = facts.index | BIT_FIELD_PLACE;
                base.field = facts.type;
                return base;
            }
            if (facts.ref == MATRIX_ELEMENT) {
                return self.matrix_element_place(base, facts.index >> 8, facts.index & 0xFF);
            }
            if (self.types.get(base.type).is_gpu_ptr) {
                base.type = facts.type;
                return base;
            }
            MemberInfo member = self.types.members_of(base.type)[facts.index];
            return self.part_place(
                base:     base,
                type:     member.type,
                index:    self.uint_constant(facts.index),
                constant: facts.index,
                offset:   member.offset,
            );
        case INDEX:
            if (facts.ref == GPU_ELEMENT) {
                self.note_gpu_use(facts.type, true);
                ValueId pointer = self.lower_expr(expr.a);
                ValueId index = self.lower_expr(expr.b);
                uint stride = self.types.get(facts.type).size;
                return {
                    .kind      = GPU,
                    .type      = facts.type,
                    .address   = self.element_address(pointer, index, stride),
                    .align     = self.types.get(facts.type).alignment,
                    .read_only = self.is_read_only(expr.a),
                };
            }
            return self.index_place(self.place(expr.a), expr.b, facts.type);
        case UNARY:
            if (expr.op == STAR || expr.op == AMP) return self.place(expr.a);
        case CALL:
            if (facts.operation != GPU_LOAD) break;
            self.note_gpu_use(facts.type, false);
            Expr callee = *self.tree().expr(expr.a);
            return {
                .kind      = GPU,
                .type      = facts.type,
                .address   = self.lower_expr(callee.a),
                .align     = self.types.get(facts.type).alignment,
                .read_only = self.is_read_only(callee.a),
            };
        default:
            break;
    }
    return { .kind = VALUE, .type = facts.target, .value = self.lower_expr(id) };
}

fn void Lowerer.note_gpu_use(&self, TypeId type, bool indexed, bool uniform = false) {
    foreach (&use : self.current().gpu_uses) {
        if (use.type != type || use.uniform != uniform) continue;
        use.indexed |= indexed;
        return;
    }
    self.current().gpu_uses.push({ type, indexed, uniform });
}

<* Note the type of the module variable `global` as a use of GPU memory when it is a buffer binding. An array
   without a length is the use of its element, with an index. An array of buffers is the use of one buffer. *>
fn void Lowerer.note_buffer_use(&self, uint global) {
    ir::Global* info = self.program.globals.get_ref((sz)global);
    if (info.kind != UNIFORM_BUFFER && info.kind != STORAGE_BUFFER) return;
    TypeId type = info.type;
    if (self.types.get(type).is_buffer_array) type = self.types.get(type).element;
    if (self.types.is_runtime_array(type)) {
        self.note_gpu_use(self.types.get(type).element, true);
        return;
    }
    self.note_gpu_use(type, false, info.kind == UNIFORM_BUFFER);
}

<* The part `index` of a struct, an array, or a vector place, with the type `type`. `constant` is the index
   when it is known, and `offset` the byte offset of the part when it is known. *>
fn Place Lowerer.part_place(&self, Place base, TypeId type, ValueId index, long constant, ulong offset) {
    if (base.swizzle != 0) {
        ValueId value = self.read(&base);
        base = { .kind = VALUE, .type = self.current().type_of(value), .value = value };
    }
    Place result = base;
    result.type = type;
    switch (base.kind) {
        case SLOT:
        case GLOBAL:
            assert(base.path_count < MAX_PATH, "the access path is too long");
            result.path[base.path_count] = (uint)index;
            result.path_count++;
        case GPU:
            if (constant >= 0) {
                result.offset += offset;
                result.align = min_align(result.align, result.offset);
            } else {
                self.fix_address(&result);
                uint stride = self.types.get(type).size;
                result.address = self.element_address(result.address, index, stride);
                result.align = min_align(result.align, stride);
            }
        case VALUE:
            if (constant >= 0) {
                result.value = self.emit({ .op = EXTRACT, .type = type, .a = (uint)base.value, .b = (uint)constant });
            } else if (self.types.kind(self.types.flat(base.type)) == VECTOR) {
                Inst extract = { .op = EXTRACT_DYNAMIC, .type = type, .a = (uint)base.value, .b = (uint)index };
                result.value = self.emit(extract);
            } else {
                SlotId slot = self.temporary(base.type);
                self.store_slot(slot, base.value);
                result = { .kind = SLOT, .type = type, .slot = slot, .path_count = 1 };
                result.path[0] = (uint)index;
            }
    }
    return result;
}

fn Place Lowerer.index_place(&self, Place base, ExprId index_expr, TypeId type) {
    ConstValue* value = self.checker.constant_of(self.file, index_expr);
    uint size = self.types.get(type).size;
    if (value) {
        long constant = (long)value.integer;
        return self.part_place(
            base:     base,
            type:     type,
            index:    self.uint_constant((ulong)constant),
            constant: constant,
            offset:   (ulong)constant * size,
        );
    }
    return self.part_place(
        base:     base,
        type:     type,
        index:    self.lower_expr(index_expr),
        constant: -1,
        offset:   0,
    );
}

fn uint swizzle_count(uint packed) => packed & 15;

fn uint swizzle_component(uint packed, uint index) => (packed >> (4 + 2 * index)) & 3;

fn Place Lowerer.swizzle_place(&self, Place base, uint packed) {
    if (base.swizzle != 0) {
        uint composed = swizzle_count(packed);
        for (uint i = 0; i < swizzle_count(packed); i++) {
            composed |= swizzle_component(base.swizzle, swizzle_component(packed, i)) << (4 + 2 * i);
        }
        packed = composed;
        base.swizzle = 0;
    }
    if (swizzle_count(packed) == 1) return self.component_place(base, swizzle_component(packed, 0));
    base.swizzle = packed;
    return base;
}

<* Component `component` of a vector place. *>
fn Place Lowerer.component_place(&self, Place base, uint component) {
    TypeId element = self.types.get(self.types.flat(base.type)).element;
    ulong offset = (ulong)component * self.types.get(element).size;
    return self.part_place(
        base:     base,
        type:     element,
        index:    self.uint_constant(component),
        constant: component,
        offset:   offset,
    );
}

fn ValueId Lowerer.read(&self, Place* place) {
    if (place.bits != 0) {
        self.fix_address(place);
        Place whole = *place;
        whole.bits = 0;
        return self.extract_bits(self.read(&whole), place.type, place.bits, place.field);
    }
    ValueId value;
    switch (place.kind) {
        case SLOT:
        case GLOBAL:
            if (place.kind == GLOBAL && self.program.globals[(sz)place.slot].kind == MESH_OUTPUT) {
                self.checker.error(
                    self.current().span, "a mesh shader cannot read its output '%s'; SPIR-V only lets it write "
                    "the outputs", self.program.globals[(sz)place.slot].name);
            }
            Op op = place.kind == SLOT ? Op.LOAD : Op.GLOBAL_LOAD;
            value = self.emit({ .op = op, .type = place.type, .a = (uint)place.slot }, place.path[:place.path_count]);
        case GPU:
            self.fix_address(place);
            value = self.emit({
                .op   = GPU_LOAD,
                .type = place.type,
                .a    = (uint)place.address,
                .b    = (uint)place.align,
                .c    = place.read_only ? 1 : 0,
            });
        case VALUE:
            value = place.value;
    }
    if (place.swizzle == 0) return value;
    uint count = swizzle_count(place.swizzle);
    uint[4] components;
    for (uint i = 0; i < count; i++) components[i] = swizzle_component(place.swizzle, i);
    TypeId element = self.types.get(self.types.flat(place.type)).element;
    TypeId type = self.types.vector(element, count);
    return self.emit({ .op = SHUFFLE, .type = type, .a = (uint)value, .b = (uint)value }, components[:count]);
}

fn void Lowerer.write(&self, Place* place, ValueId value) {
    if (place.bits != 0) {
        self.fix_address(place);
        Place whole = *place;
        whole.bits = 0;
        ValueId merged = self.insert_bits(
            whole: self.read(&whole),
            value: value,
            owner: place.type,
            bits:  place.bits,
        );
        self.write(&whole, merged);
        return;
    }
    if (place.swizzle != 0) {
        Place whole = *place;
        whole.swizzle = 0;
        TypeId element = self.types.get(self.types.flat(place.type)).element;
        for (uint i = 0; i < swizzle_count(place.swizzle); i++) {
            Place part = self.component_place(whole, swizzle_component(place.swizzle, i));
            ValueId component = self.emit({ .op = EXTRACT, .type = element, .a = (uint)value, .b = i });
            self.write(&part, component);
        }
        return;
    }
    switch (place.kind) {
        case SLOT:
        case GLOBAL:
            Op op = place.kind == SLOT ? Op.STORE : Op.GLOBAL_STORE;
            Inst store = { .op = op, .type = check::VOID_TYPE, .a = (uint)place.slot, .b = (uint)value };
            self.emit(store, place.path[:place.path_count]);
        case GPU:
            self.fix_address(place);
            Inst store = { .op = GPU_STORE, .type = check::VOID_TYPE, .a = (uint)place.address, .b = (uint)value };
            store.c = place.align;
            self.emit(store);
        case VALUE:
            unreachable("the checker accepted an assignment to a value");
    }
}

// --- Resources ---

<* A resource: a resource module variable, or one element of an array of them. `RESOURCE` has the variable in
   `a`, the index in `b` or NO_VALUE, and 1 in `c` when the index is not a constant. Such an index can differ
   between invocations, so the access is non-uniform (language, section 9). *>
fn ValueId Lowerer.lower_resource(&self, ExprId id) {
    Inst inst = self.resource_inst(id);
    return self.emit(inst);
}

<* How an index into an array of resources varies: 0 for a constant, 2 for an index marked with
   `c3sl::uniform`, and 1, non-uniform, for any other index (language, section 9). *>
fn uint Lowerer.index_kind(&self, ExprId expr, ValueId index) {
    if (self.checker.constant_of(self.file, expr) != null) return 0;
    return self.current().inst(index).op == UNIFORM ? 2 : 1;
}

<* The RESOURCE instruction of the resource expression `id`, without emitting it. `c` is its index kind. *>
fn Inst Lowerer.resource_inst(&self, ExprId id) {
    Expr expr = *self.tree().expr(id);
    while (expr.kind == PAREN) {
        id = expr.a;
        expr = *self.tree().expr(id);
    }
    TypeId type = self.facts(id).type;
    if (expr.kind == INDEX) {
        uint global = self.facts(expr.a).index;
        ValueId index = self.lower_expr(expr.b);
        return { .op = RESOURCE, .type = type, .a = global, .b = (uint)index, .c = self.index_kind(expr.b, index) };
    }
    return { .op = RESOURCE, .type = type, .a = self.facts(id).index, .b = (uint)NO_VALUE };
}

<* A built-in method of a resource. The arguments are the resource, then the method arguments in the order
   of the parameters. An atomic method of an image needs the variable and not a loaded image, so its first
   argument is NO_VALUE, and `b` and `c` have the variable and the index of its RESOURCE instruction, and
   IMAGE_ATOMIC_NON_UNIFORM in `a` stands for its `c` (language, section 17.2). *>
fn ValueId Lowerer.lower_resource_method(&self, Expr expr, ExprFacts facts) {
    SyntaxTree* tree = self.tree();
    FunctionInfo method = self.checker.functions[facts.function];
    Inst inst = { .op = RESOURCE_METHOD, .type = facts.type, .a = facts.index };
    List{uint} values;
    values.tinit();
    if (ResourceMethod::from_ordinal(facts.index & 0xFF) == ATOMIC) {
        Inst resource = self.resource_inst(tree.expr(expr.a).a);
        inst.b = resource.a;
        inst.c = resource.b;
        if (resource.c == 1) inst.a |= IMAGE_ATOMIC_NON_UNIFORM;
        if (resource.c == 2) inst.a |= IMAGE_ATOMIC_UNIFORM_INDEX;
        values.push((uint)NO_VALUE);
    } else {
        values.push((uint)self.lower_resource(tree.expr(expr.a).a));
    }
    for (uint i = 1; i < method.params_count; i++) values.push((uint)NO_VALUE);
    foreach (position, arg : tree.ids(expr.list)) {
        Expr item = *tree.expr((ExprId)arg);
        sz param = item.kind == NAMED_ARG ? (sz)self.facts((ExprId)arg).index : (sz)position;
        ExprId value = item.kind == NAMED_ARG ? item.a : (ExprId)arg;
        values.set(param + 1, (uint)self.lower_expr(value));
    }
    return self.emit(inst, values.array_view());
}

<* A method of a ray query. The receiver is a `RayQuery` slot, or the target of a pointer to one. The
   checker allows a ray query only as a whole slot, so its place has no path. *>
fn ValueId Lowerer.lower_ray_query_method(&self, Expr expr, ExprFacts facts) {
    SyntaxTree* tree = self.tree();
    FunctionInfo method = self.checker.functions[facts.function];
    Place query = self.receiver_place(tree.expr(expr.a).a);
    assert(query.kind == SLOT && query.path_count == 0, "the checker accepted a ray query that is not a slot");
    TypeId query_type = self.current().slots[(sz)query.slot].type;
    List{uint} values;
    values.tinit();
    values.push((uint)self.emit({ .op = SLOT_POINTER, .type = query_type, .a = (uint)query.slot }));
    for (uint i = 1; i < method.params_count; i++) values.push((uint)NO_VALUE);
    foreach (position, arg : tree.ids(expr.list)) {
        Expr item = *tree.expr((ExprId)arg);
        sz param = item.kind == NAMED_ARG ? (sz)self.facts((ExprId)arg).index : (sz)position;
        ExprId value = item.kind == NAMED_ARG ? item.a : (ExprId)arg;
        values.set(param + 1, (uint)self.lower_expr(value));
    }
    ValueId result = self.emit({ .op = RAY_QUERY_METHOD, .type = facts.type, .a = facts.index }, values.array_view());
    return facts.type == check::VOID_TYPE ? NO_VALUE : result;
}

<* The module variable, as an index + 1, that the payload argument of `trace_ray` or the data argument of
   `execute_callable` names: a payload or callable data local, or the target of a pointer to one. 0 after an
   error, when the target is something else (language, section 8.5). *>
fn uint Lowerer.ray_data_target(&self, ExprId value, RayFunction kind) {
    bool address;
    ExprId name = self.checker.ray_data_name(self.file, value, &address);
    Place place = self.place(name);
    bool payload = kind == TRACE_RAY;
    if (place.kind == GLOBAL && place.path_count == 0) {
        GlobalKind target = self.program.globals[(sz)place.slot].kind;
        if (payload && (target == RAY_PAYLOAD || target == INCOMING_RAY_PAYLOAD)) return (uint)place.slot + 1;
        if (!payload && (target == CALLABLE_DATA || target == INCOMING_CALLABLE_DATA)) return (uint)place.slot + 1;
    }
    self.checker.error(
        self.checker.expr_span(self.file, value), payload
            ? "this pointer does not point to a payload: its target must be a whole local variable whose address "
              "goes to 'trace_ray', directly or through a function, or the incoming payload"
            : "this pointer does not point to callable data: its target must be a whole local variable whose "
              "address goes to 'execute_callable', directly or through a function, or the incoming callable data");
    return 0;
}

<* A ray tracing built-in function. The payload of `trace_ray` and the data of `execute_callable` are not
   values: the instruction names the module variable, in `b`. *>
fn ValueId Lowerer.lower_ray_function(&self, Expr expr, ExprFacts facts) {
    SyntaxTree* tree = self.tree();
    FunctionInfo callee = self.checker.functions[facts.function];
    RayFunction kind = RayFunction::from_ordinal(facts.index);
    bool has_data = kind == TRACE_RAY || kind == EXECUTE_CALLABLE;
    uint data_param = has_data ? check::ray_data_param(kind) : uint::max;
    List{uint} values;
    values.tinit();
    for (uint i = 0; i < callee.params_count; i++) values.push((uint)NO_VALUE);
    uint global = 0;
    foreach (position, arg : tree.ids(expr.list)) {
        Expr item = *tree.expr((ExprId)arg);
        uint param = item.kind == NAMED_ARG ? self.facts((ExprId)arg).index : (uint)position;
        ExprId value = item.kind == NAMED_ARG ? item.a : (ExprId)arg;
        if (param == data_param) {
            global = self.ray_data_target(value, kind);
            continue;
        }
        values.set(param, (uint)self.lower_expr(value));
    }
    for (uint i = 0; i < callee.params_count; i++) {
        if (i == data_param || values[i] != (uint)NO_VALUE) continue;
        ParamInfo param = self.checker.params[(sz)(callee.params_start + i)];
        uint saved = self.file;
        self.file = callee.decl.file;
        FactsRedirect saved_facts = self.checker.use_facts(facts.function);
        values.set(i, (uint)self.lower_expr(param.default_value));
        self.checker.restore_facts(saved_facts);
        self.file = saved;
    }
    if (has_data && global == 0) return NO_VALUE;
    if (has_data) values.remove_at(data_param);
    Inst inst = { .op = RAY_FUNCTION, .type = facts.type, .a = facts.index, .b = global - 1 };
    ValueId result = self.emit(inst, values.array_view());
    return facts.type == check::VOID_TYPE ? NO_VALUE : result;
}

// --- Math functions ---

fn ValueId Lowerer.math(&self, MathFunction function, TypeId type, uint[] args) {
    return self.emit({ .op = MATH, .type = type, .a = (uint)function.ordinal }, args);
}

<* A math function (language, section 13). `MATH` is one GLSL.std.450 instruction or a core instruction
   for each function. The others become plain operations here, with the meaning of the C3 macros: `lerp` is
   `x + (y - x) * amount`, `log(x, base)` is `ln(x) / ln(base)`, `deg_to_rad(x)` is `x * (PI / 180)`,
   `rad_to_deg(x)` is `x * (180 / PI)`, `sqr(x)` is `x * x`, `hypot(x, y)` is `sqrt(sqr(x) + sqr(y))`, and
   `sum`, `product`, `min`, and `max` of a vector combine its elements in order. *>
fn ValueId Lowerer.lower_math(&self, Expr expr, ExprFacts facts) {
    SyntaxTree* tree = self.tree();
    MathFunction function = MathFunction::from_ordinal(facts.index);
    if (function == BITCAST) {
        ValueId value = self.lower_expr((ExprId)tree.ids(expr.list)[0]);
        return self.math(BITCAST, facts.type, { (uint)value });
    }
    List{uint} values;
    values.tinit();
    if (facts.function == 1) values.push((uint)self.lower_expr(tree.expr(expr.a).a));
    foreach (arg : tree.ids(expr.list)) values.push((uint)self.lower_expr((ExprId)arg));
    TypeId type = facts.type;
    TypeId operand = self.current().type_of((ValueId)values[0]);
    switch (function) {
        case LERP:
            ValueId diff = self.emit({ .op = SUB, .type = operand, .a = values[1], .b = values[0] });
            ValueId amount = (ValueId)values[2];
            if (self.types.kind(self.types.flat(operand)) == VECTOR) {
                amount = self.emit({ .op = SPLAT, .type = operand, .a = (uint)amount });
            }
            ValueId scaled = self.emit({ .op = MUL, .type = operand, .a = (uint)diff, .b = (uint)amount });
            return self.emit({ .op = ADD, .type = operand, .a = values[0], .b = (uint)scaled });
        case LOG:
            ValueId x = self.math(LN, operand, { values[0] });
            ValueId base = self.math(LN, operand, { values[1] });
            return self.emit({ .op = DIV, .type = operand, .a = (uint)x, .b = (uint)base });
        case DEG_TO_RAD:
        case RAD_TO_DEG:
            double factor = function == DEG_TO_RAD ? math::PI / 180 : 180 / math::PI;
            ValueId scale = self.constant(operand, check::float_value(factor));
            return self.emit({ .op = MUL, .type = operand, .a = values[0], .b = (uint)scale });
        case REFRACT: return self.lower_refract((ValueId)values[0], (ValueId)values[1], (ValueId)values[2]);
        case CLZ:
        case CTZ:
            // The GLSL.std.450 instructions have no bit number for 0. C3 gives 32.
            ValueId none = self.zero(operand);
            ValueId empty = self.emit({ .op = EQ, .type = check::BOOL_TYPE, .a = values[0], .b = (uint)none });
            MathFunction find = function == CLZ ? MathFunction.FIND_MSB : MathFunction.FIND_LSB;
            ValueId bit = self.math(find, type, { values[0] });
            if (function == CLZ) {
                ValueId top = self.constant(type, check::int_value(31));
                bit = self.emit({ .op = SUB, .type = type, .a = (uint)top, .b = (uint)bit });
            }
            ValueId width = self.constant(type, check::int_value(32));
            return self.math(SELECT, type, { (uint)empty, (uint)width, (uint)bit });
        case IS_FINITE:
            // OpIsFinite needs the capability Kernel, which Vulkan does not have.
            ValueId nan = self.math(IS_NAN, type, { values[0] });
            ValueId inf = self.math(IS_INF, type, { values[0] });
            ValueId either = self.emit({ .op = BIT_OR, .type = type, .a = (uint)nan, .b = (uint)inf });
            return self.emit({ .op = NOT, .type = type, .a = (uint)either });
        case SQR:
            return self.emit({ .op = MUL, .type = operand, .a = values[0], .b = values[0] });
        case HYPOT:
            ValueId xx = self.emit({ .op = MUL, .type = operand, .a = values[0], .b = values[0] });
            ValueId yy = self.emit({ .op = MUL, .type = operand, .a = values[1], .b = values[1] });
            ValueId total = self.emit({ .op = ADD, .type = operand, .a = (uint)xx, .b = (uint)yy });
            return self.math(SQRT, operand, { (uint)total });
        case SATURATE:
            ValueId zero = self.constant(operand, check::float_value(0.0));
            ValueId one = self.constant(operand, check::float_value(1.0));
            return self.math(CLAMP, operand, { values[0], (uint)zero, (uint)one });
        case SUM:
        case PRODUCT:
        case MIN_ELEMENT:
        case MAX_ELEMENT:
            uint length = self.types.get(self.types.flat(operand)).length;
            ValueId result = self.emit({ .op = EXTRACT, .type = type, .a = values[0], .b = 0 });
            for (uint i = 1; i < length; i++) {
                ValueId part = self.emit({ .op = EXTRACT, .type = type, .a = values[0], .b = i });
                switch (function) {
                    case SUM: result = self.emit({ .op = ADD, .type = type, .a = (uint)result, .b = (uint)part });
                    case PRODUCT: result = self.emit({ .op = MUL, .type = type, .a = (uint)result, .b = (uint)part });
                    case MIN_ELEMENT: result = self.math(MIN, type, { (uint)result, (uint)part });
                    default: result = self.math(MAX, type, { (uint)result, (uint)part });
                }
            }
            return result;
        case COMP_LT: return self.emit({ .op = LT, .type = type, .a = values[0], .b = values[1] });
        case COMP_LE: return self.emit({ .op = LE, .type = type, .a = values[0], .b = values[1] });
        case COMP_EQ: return self.emit({ .op = EQ, .type = type, .a = values[0], .b = values[1] });
        case COMP_GT: return self.emit({ .op = GT, .type = type, .a = values[0], .b = values[1] });
        case COMP_GE: return self.emit({ .op = GE, .type = type, .a = values[0], .b = values[1] });
        case COMP_NE: return self.emit({ .op = NE, .type = type, .a = values[0], .b = values[1] });
        case COLUMN:
        case ROW:
        case SET_COLUMN:
        case SET_ROW:
            ConstValue* index = self.checker.constant_of(self.file, (ExprId)tree.ids(expr.list)[0]);
            return self.lower_matrix_part(
                function: function,
                type:     type,
                values:   values.array_view(),
                constant: index ? (long)index.integer : -1,
            );
        default:
            return self.math(function, type, values.array_view());
    }
}

<* `v.refract(n, ratio)` with the meaning of the C3 method. GLSL.std.450 `Refract` gives the zero vector on total
   internal reflection, and C3 gives `v`. With `c = dot(v, n)` and `k = 1 - ratio * ratio * (1 - c * c)`, the
   result is `v` when `k < 0`, or `ratio * v - (ratio * c + sqrt(k)) * n`. *>
fn ValueId Lowerer.lower_refract(&self, ValueId v, ValueId n, ValueId ratio) {
    TypeId vector = self.current().type_of(v);
    TypeId scalar = self.types.get(self.types.flat(vector)).element;
    uint one = (uint)self.constant(scalar, check::float_value(1.0));
    uint c = (uint)self.math(DOT, scalar, { (uint)v, (uint)n });
    uint cc = (uint)self.emit({ .op = MUL, .type = scalar, .a = c, .b = c });
    uint sine = (uint)self.emit({ .op = SUB, .type = scalar, .a = one, .b = cc });
    uint square = (uint)self.emit({ .op = MUL, .type = scalar, .a = (uint)ratio, .b = (uint)ratio });
    uint scaled = (uint)self.emit({ .op = MUL, .type = scalar, .a = square, .b = sine });
    uint k = (uint)self.emit({ .op = SUB, .type = scalar, .a = one, .b = scaled });
    uint along = (uint)self.emit({ .op = MUL, .type = scalar, .a = (uint)ratio, .b = c });
    uint root = (uint)self.math(SQRT, scalar, { k });
    uint factor = (uint)self.emit({ .op = ADD, .type = scalar, .a = along, .b = root });
    uint ratios = (uint)self.emit({ .op = SPLAT, .type = vector, .a = (uint)ratio });
    uint factors = (uint)self.emit({ .op = SPLAT, .type = vector, .a = factor });
    uint bent = (uint)self.emit({ .op = MUL, .type = vector, .a = ratios, .b = (uint)v });
    uint normal = (uint)self.emit({ .op = MUL, .type = vector, .a = factors, .b = (uint)n });
    uint result = (uint)self.emit({ .op = SUB, .type = vector, .a = bent, .b = normal });
    uint zero = (uint)self.zero(scalar);
    uint total = (uint)self.emit({ .op = LT, .type = check::BOOL_TYPE, .a = k, .b = zero });
    return self.math(SELECT, vector, { total, (uint)v, result });
}

<* A read of a bitstruct field: shift the backing integer and keep the bits of the field. A signed field
   gets the sign of its high bit, and a bool field is true when its bit is set. *>
fn ValueId Lowerer.lower_bit_field(&self, Expr expr, ExprFacts facts) {
    return self.extract_bits(self.lower_expr(expr.a), self.facts(expr.a).type, facts.index, facts.type);
}

<* The field `bits` (as in `Place.bits`) of the value `whole` of the bitstruct `owner`, as a value of the type
   `field_type`: a left shift that drops the bits above the field, then a right shift. *>
fn ValueId Lowerer.extract_bits(&self, ValueId whole, TypeId owner, uint bits, TypeId field_type) {
    TypeId backing = self.types.flat(owner);
    uint width = self.types.get(backing).size * 8;
    uint low = bits & 0xff;
    uint high = (bits >> 8) & 0xff;
    ValueId value = self.emit({ .op = CONVERT, .type = backing, .a = (uint)whole });
    TypeId field = self.types.flat(field_type);
    bool signed = self.types.get(field).is_signed;
    if (signed) {
        TypeId signed_type = width == 64 ? check::LONG_TYPE : check::INT_TYPE;
        value = self.emit({ .op = CONVERT, .type = signed_type, .a = (uint)value });
        backing = signed_type;
    }
    ValueId left = self.constant(backing, check::int_value((int128)(width - 1 - high)));
    ValueId right = self.constant(backing, check::int_value((int128)(width - 1 - high + low)));
    value = self.emit({ .op = SHL, .type = backing, .a = (uint)value, .b = (uint)left });
    value = self.emit({ .op = SHR, .type = backing, .a = (uint)value, .b = (uint)right });
    if (field == check::BOOL_TYPE) {
        ValueId zero = self.constant(backing, check::int_value(0));
        return self.emit({ .op = NE, .type = check::BOOL_TYPE, .a = (uint)value, .b = (uint)zero });
    }
    if (field == backing) return value;
    return self.emit({ .op = CONVERT, .type = field_type, .a = (uint)value });
}

<* A bitstruct from an initializer list that is not a constant: zero, with each field of the list inserted. *>
fn ValueId Lowerer.lower_bitstruct_init(&self, uint[] elements, TypeId type) {
    SyntaxTree* tree = self.tree();
    ValueId whole = self.zero(type);
    foreach (position, element : elements) {
        Expr item = *tree.expr((ExprId)element);
        uint bits;
        ValueId value;
        if (item.kind == DESIGNATOR) {
            bits = self.facts((ExprId)element).index;
            value = item.a == syntax::NO_EXPR
                ? self.constant(check::BOOL_TYPE, check::bool_value(true))
                : self.lower_expr(item.a);
        } else {
            bits = self.checker.bit_field_at(self.types.flat(type), (uint)position, {}).bits;
            value = self.lower_expr((ExprId)element);
        }
        whole = self.insert_bits(
            whole: whole,
            value: value,
            owner: type,
            bits:  bits,
        );
    }
    return whole;
}

<* The value `whole` of the bitstruct `owner` with `value` in the field `bits` (as in `Place.bits`). The bits
   of the value above the width of the field are dropped, as in C3. *>
fn ValueId Lowerer.insert_bits(&self, ValueId whole, ValueId value, TypeId owner, uint bits) {
    TypeId backing = self.types.flat(owner);
    uint width = self.types.get(backing).size * 8;
    uint low = bits & 0xff;
    uint high = (bits >> 8) & 0xff;
    ulong all = width == 64 ? ~0ul : (1ul << width) - 1;
    ulong ones = high - low + 1 == 64 ? ~0ul : (1ul << (high - low + 1)) - 1;
    ulong mask = (ones << low) & all;
    ValueId field = self.emit({ .op = CONVERT, .type = backing, .a = (uint)value });
    ValueId shift = self.constant(backing, check::int_value((int128)low));
    field = self.emit({ .op = SHL, .type = backing, .a = (uint)field, .b = (uint)shift });
    ValueId keep = self.constant(backing, check::int_value((int128)mask));
    field = self.emit({ .op = BIT_AND, .type = backing, .a = (uint)field, .b = (uint)keep });
    ValueId rest = self.constant(backing, check::int_value((int128)(~mask & all)));
    ValueId base = self.emit({ .op = CONVERT, .type = backing, .a = (uint)whole });
    base = self.emit({ .op = BIT_AND, .type = backing, .a = (uint)base, .b = (uint)rest });
    base = self.emit({ .op = BIT_OR, .type = backing, .a = (uint)base, .b = (uint)field });
    return self.emit({ .op = CONVERT, .type = owner, .a = (uint)base });
}

// --- Matrices ---

<* The element of a matrix place in column `column` and row `row`. *>
fn Place Lowerer.matrix_element_place(&self, Place base, uint column, uint row) {
    TypeId column_type = self.types.get(self.types.flat(base.type)).element;
    Place part = self.part_place(
        base:     base,
        type:     column_type,
        index:    self.uint_constant(column),
        constant: column,
        offset:   (ulong)column * self.types.get(column_type).size,
    );
    return self.component_place(part, row);
}

<* A matrix from an initializer list: the elements in column order, `.mRC = value`, or `.m = { ... }`. A
   missing element is zero. *>
fn ValueId Lowerer.lower_matrix_init(&self, uint[] elements, TypeId type) {
    SyntaxTree* tree = self.tree();
    TypeInfo info = *self.types.get(self.types.flat(type));
    TypeId scalar = self.types.get(info.element).element;
    uint count = info.length;
    ValueId[16] values;
    for (uint i = 0; i < count * count; i++) values[i] = NO_VALUE;
    uint position;
    foreach (element : elements) {
        Expr item = *tree.expr((ExprId)element);
        if (item.kind != DESIGNATOR) {
            values[position++] = self.lower_expr((ExprId)element);
            continue;
        }
        if (tree.text(item.token) == "m") {
            foreach (index, inner : tree.ids(tree.expr(item.a).list)) values[index] = self.lower_expr((ExprId)inner);
            continue;
        }
        uint packed = self.facts((ExprId)element).index;
        values[(packed >> 8) * count + (packed & 0xFF)] = self.lower_expr(item.a);
    }
    ValueId zero = NO_VALUE;
    ValueId[4] columns;
    for (uint column = 0; column < count; column++) {
        ValueId[4] parts;
        for (uint row = 0; row < count; row++) {
            ValueId value = values[column * count + row];
            if (value == NO_VALUE) {
                if (zero == NO_VALUE) zero = self.zero(scalar);
                value = zero;
            }
            parts[row] = value;
        }
        columns[column] = self.emit({ .op = CONSTRUCT, .type = info.element }, (uint[])parts[:count]);
    }
    return self.emit({ .op = CONSTRUCT, .type = type }, (uint[])columns[:count]);
}

<* `column(i)`, `row(i)`, `set_column(i, v)`, or `set_row(i, v)` of the matrix `values[0]`. `constant` is the
   index when it is a constant, or -1. An index that is not a constant goes through a temporary variable. *>
fn ValueId Lowerer.lower_matrix_part(&self, MathFunction function, TypeId type, uint[] values, long constant) {
    ValueId matrix = (ValueId)values[0];
    TypeId matrix_type = self.current().type_of(matrix);
    TypeInfo info = *self.types.get(self.types.flat(matrix_type));
    TypeId scalar = self.types.get(info.element).element;
    ValueId index = constant >= 0 ? self.uint_constant((ulong)constant) : (ValueId)values[1];
    switch (function) {
        case COLUMN:
            Place base = { .kind = VALUE, .type = matrix_type, .value = matrix };
            Place part = self.part_place(
                base:     base,
                type:     info.element,
                index:    index,
                constant: constant,
                offset:   0,
            );
            return self.read(&part);
        case ROW:
            ValueId[4] parts;
            for (uint column = 0; column < info.length; column++) {
                ValueId vector = self.emit({ .op = EXTRACT, .type = info.element, .a = (uint)matrix, .b = column });
                parts[column] = constant >= 0
                    ? self.emit({ .op = EXTRACT, .type = scalar, .a = (uint)vector, .b = (uint)constant })
                    : self.emit({ .op = EXTRACT_DYNAMIC, .type = scalar, .a = (uint)vector, .b = (uint)index });
            }
            return self.emit({ .op = CONSTRUCT, .type = type }, (uint[])parts[:info.length]);
        default:
            SlotId slot = self.temporary(matrix_type);
            self.store_slot(slot, matrix);
            ValueId vector = (ValueId)values[2];
            if (function == SET_COLUMN) {
                Place target = { .kind = SLOT, .type = info.element, .slot = slot, .path_count = 1 };
                target.path[0] = (uint)index;
                self.write(&target, vector);
            } else {
                for (uint column = 0; column < info.length; column++) {
                    Place target = { .kind = SLOT, .type = scalar, .slot = slot, .path_count = 2 };
                    target.path[0] = (uint)self.uint_constant(column);
                    target.path[1] = (uint)index;
                    ValueId part = self.emit({ .op = EXTRACT, .type = scalar, .a = (uint)vector, .b = column });
                    self.write(&target, part);
                }
            }
            return self.load_slot(slot);
    }
}

// --- foreach and switch ---

<* `foreach` or `foreach_r`: a loop over an index slot. The first local of the statement is the index and the
   second the value, or a local pointer to the element with `&`. A collection that is a value goes to a
   temporary slot first, so that the loop can index it. *>
fn void Lowerer.lower_foreach(&self, StmtId id, Stmt stmt) {
    SyntaxTree* tree = self.tree();
    bool reverse = tree.text(stmt.token) == "foreach_r";
    uint first = self.checker.file_facts(self.file).stmt_locals[(sz)id] - self.info.locals_start;
    SlotId index_slot = (SlotId)first;
    SlotId value_slot = (SlotId)(first + 1);
    TypeId index_type = self.current().slots[(sz)index_slot].type;
    Place collection = self.place(stmt.a);
    self.fix_address(&collection);
    if (collection.swizzle != 0) {
        ValueId value = self.read(&collection);
        collection = { .kind = VALUE, .type = self.current().type_of(value), .value = value };
    }
    TypeInfo info = *self.types.get(self.types.flat(collection.type));
    if (collection.kind == VALUE && info.kind == ARRAY) {
        SlotId copy = self.temporary(collection.type);
        self.store_slot(copy, collection.value);
        collection = { .kind = SLOT, .type = collection.type, .slot = copy };
    }
    ValueId length = self.constant(index_type, check::int_value(info.length));
    ValueId zero = self.zero(index_type);
    self.store_slot(index_slot, reverse ? length : zero);
    Function* ir = self.current();
    BlockId condition_block = ir.add_block();
    BlockId body_block = ir.add_block();
    BlockId continue_block = ir.add_block();
    ItemId item = self.add_item({
        .kind   = LOOP,
        .first  = condition_block,
        .second = body_block,
        .third  = continue_block,
    });
    BlockId saved = self.block;
    self.block = condition_block;
    ValueId test = self.binary(
        op:   reverse ? Op.GT : Op.LT,
        type: check::BOOL_TYPE,
        a:    self.load_slot(index_slot),
        b:    reverse ? zero : length,
    );
    self.block = body_block;
    self.terminated = false;
    ValueId one = self.constant(index_type, check::int_value(1));
    if (reverse) self.store_slot(index_slot, self.binary(SUB, index_type, self.load_slot(index_slot), one));
    ValueId index = self.load_slot(index_slot);
    Place element = self.part_place(
        base:     collection,
        type:     info.element,
        index:    index,
        constant: -1,
        offset:   0,
    );
    if (stmt.by_ref) {
        self.fix_address(&element);
        self.pointers.set((sz)value_slot, element);
    } else {
        TypeId value_type = self.current().slots[(sz)value_slot].type;
        self.store_slot(value_slot, self.convert(self.read(&element), info.element, value_type));
    }
    self.enter_target(stmt.label, true);
    sz mark = self.defers.len();
    self.lower_stmt(stmt.body);
    self.end_scope(mark);
    self.block = continue_block;
    self.terminated = false;
    if (!reverse) self.store_slot(index_slot, self.binary(ADD, index_type, self.load_slot(index_slot), one));
    self.current().item(item).value = test;
    self.block = saved;
    self.terminated = false;
    self.leave_target();
}

<* The largest number of selector values that the cases of a switch can expand to for `OpSwitch`. A switch
   with more, or with a case that is not an integer constant, selects its body with comparisons first. *>
const uint MAX_SWITCH_LITERALS = 256;

<* The most tests of switch cases that the lowering nests, each in the `else` of the test before it
   (select_body). Nested tests stop at the first match, so they run faster than tests that follow one another,
   but SPIR-V limits the depth of nested control flow. *>
const uint MAX_NESTED_CASES = 64;

<* A switch. Each case with statements, and the last case, starts a body; an empty case shares the next
   body. When each case is an integer constant, the value is the selector of `OpSwitch`. Otherwise the cases
   are tested in source order, as in C3, and the number of the first body that matches is the selector. *>
fn void Lowerer.lower_switch(&self, Stmt stmt) {
    SyntaxTree* tree = self.tree();
    uint[] cases = tree.ids(stmt.list);
    List{uint} body_of;
    body_of.tinit();
    uint bodies = 0;
    sz pending = 0;
    foreach (index, case_id : cases) {
        body_of.push(0);
        if (tree.ids(tree.stmt((StmtId)case_id).list).len == 0 && index != cases.len - 1) continue;
        for (sz i = pending; i <= (sz)index; i++) body_of.set((usz)i, bodies);
        pending = (sz)index + 1;
        bodies++;
    }
    int default_body = -1;
    foreach (index, case_id : cases) {
        if (tree.stmt((StmtId)case_id).kind == DEFAULT) default_body = (int)body_of[index];
    }
    ValueId value = stmt.a != syntax::NO_EXPR ? self.lower_expr(stmt.a) : NO_VALUE;
    Function* ir = self.current();
    uint targets_start = (uint)ir.switch_targets.len();
    ValueId selector;
    if (self.switch_literals(stmt, cases, body_of.array_view())) {
        selector = value;
        TypeInfo* base = self.types.get(self.base(self.current().type_of(value)));
        if (base.size < 4) {
            selector = self.emit({ .op = CONVERT, .type = base.is_signed ? check::INT_TYPE : check::UINT_TYPE,
                .a = (uint)value });
        }
    } else {
        selector = self.select_body(value, cases, body_of.array_view(), default_body, bodies);
        for (uint body = 0; body < bodies; body++) self.current().switch_targets.push({ body, body });
    }
    ir = self.current();
    uint bodies_start = (uint)ir.switch_bodies.len();
    for (uint body = 0; body < bodies; body++) ir.switch_bodies.push(ir.add_block());
    ir.switches.push({
        .targets_start = targets_start,
        .targets_count = (uint)ir.switch_targets.len() - targets_start,
        .bodies_start  = bodies_start,
        .bodies_count  = bodies,
        .default_body  = default_body,
    });
    self.add_item({ .kind = SWITCH, .value = selector, .index = (uint)ir.switches.len() - 1 });
    BlockId saved = self.block;
    self.enter_target(stmt.label, false);
    foreach (index, case_id : cases) {
        uint[] body = tree.ids(tree.stmt((StmtId)case_id).list);
        if (body.len == 0 && index != cases.len - 1) continue;
        self.block = self.current().switch_bodies[(sz)(bodies_start + body_of[index])];
        self.terminated = false;
        sz mark = self.defers.len();
        bool falls = body.len > 0 && tree.stmt((StmtId)body[^1]).kind == NEXTCASE;
        foreach (position, child : body) {
            if (falls && position == body.len - 1) break;
            self.lower_stmt((StmtId)child);
        }
        self.end_scope(mark);
        if (falls && !self.terminated) {
            self.add_item({ .kind = NEXTCASE });
            self.terminated = true;
        }
    }
    self.block = saved;
    self.terminated = false;
    self.leave_target();
}

<* When each case of the switch is an integer constant or a constant range, add the `OpSwitch` targets for
   them and return true. Otherwise add nothing and return false. *>
fn bool Lowerer.switch_literals(&self, Stmt stmt, uint[] cases, uint[] body_of) {
    if (stmt.a == syntax::NO_EXPR) return false;
    TypeId type = self.facts(stmt.a).target;
    TypeInfo* base = self.types.get(self.base(type));
    if (base.kind != INTEGER) return false;
    SyntaxTree* tree = self.tree();
    ulong total = 0;
    foreach (case_id : cases) {
        Stmt item = *tree.stmt((StmtId)case_id);
        if (item.kind == DEFAULT) continue;
        long low;
        long high;
        if (!self.case_constant(item.a, type, &low)) return false;
        high = low;
        if (item.b != syntax::NO_EXPR && !self.case_constant(item.b, type, &high)) return false;
        total += (ulong)(high - low) + 1;
        if (total > MAX_SWITCH_LITERALS) return false;
    }
    ulong mask = base.size == 8 ? ~0ul : 0xFFFF_FFFF;
    foreach (index, case_id : cases) {
        Stmt item = *tree.stmt((StmtId)case_id);
        if (item.kind == DEFAULT) continue;
        long low;
        long high;
        self.case_constant(item.a, type, &low);
        high = low;
        if (item.b != syntax::NO_EXPR) self.case_constant(item.b, type, &high);
        for (long v = low; v <= high; v++) self.current().switch_targets.push({ (ulong)v & mask, body_of[index] });
    }
    return true;
}

<* The value of the case expression `id` at the type `type`, when it is an integer constant. *>
fn bool Lowerer.case_constant(&self, ExprId id, TypeId type, long* result) {
    ConstValue* value = self.checker.constant_of(self.file, id);
    if (!value) return false;
    ConstValue converted = self.checker.convert_value(*value, self.facts(id).type, type);
    if (converted.kind != INT) return false;
    *result = (long)converted.integer;
    return true;
}

<* The number of the first body whose case matches, tested in source order; `default`, or `bodies` when there is
   no `default`, when none matches. A switch without a value tests each case as a condition. Each test is in the
   `else` of the test before it, in groups of MAX_NESTED_CASES. With more cases, each group comes after the one
   before it, and it runs only while no case matched yet: so a switch with many cases does not nest deeply. *>
fn ValueId Lowerer.select_body(&self, ValueId value, uint[] cases, uint[] body_of, int default_body, uint bodies) {
    SyntaxTree* tree = self.tree();
    SlotId slot = self.temporary(check::UINT_TYPE);
    uint none = default_body >= 0 ? (uint)default_body : bodies;
    bool grouped = cases.len > MAX_NESTED_CASES;
    self.store_slot(slot, self.uint_constant(grouped ? uint::max : none));
    BlockId saved = self.block;
    uint in_group = 0;
    foreach (index, case_id : cases) {
        Stmt item = *tree.stmt((StmtId)case_id);
        if (item.kind == DEFAULT) continue;
        if (grouped && in_group == 0) self.block = self.unmatched(slot);
        ValueId test = self.case_test(value, item);
        Function* ir = self.current();
        BlockId then_block = ir.add_block();
        BlockId else_block = ir.add_block();
        self.add_item({ .kind = IF, .value = test, .first = then_block, .second = else_block });
        self.block = then_block;
        self.store_slot(slot, self.uint_constant(body_of[index]));
        self.block = else_block;
        in_group++;
        if (grouped && in_group == MAX_NESTED_CASES) {
            in_group = 0;
            self.block = saved;
        }
    }
    if (grouped) {
        self.block = saved;
        self.block = self.unmatched(slot);
        self.store_slot(slot, self.uint_constant(none));
    }
    self.block = saved;
    return self.load_slot(slot);
}

<* The test of the case `item` of a switch on `value`, or of a switch without a value when `value` is NO_VALUE. *>
fn ValueId Lowerer.case_test(&self, ValueId value, Stmt item) {
    if (value == NO_VALUE) return self.condition(item.a);
    if (item.b == syntax::NO_EXPR) return self.binary(EQ, check::BOOL_TYPE, value, self.lower_expr(item.a));
    ValueId low = self.binary(GE, check::BOOL_TYPE, value, self.lower_expr(item.a));
    ValueId high = self.binary(LE, check::BOOL_TYPE, value, self.lower_expr(item.b));
    return self.binary(BIT_AND, check::BOOL_TYPE, low, high);
}

<* Add `if (slot == uint::max) { }` to the current block, and return the block of its body. *>
fn BlockId Lowerer.unmatched(&self, SlotId slot) {
    ValueId none = self.binary(EQ, check::BOOL_TYPE, self.load_slot(slot), self.uint_constant(uint::max));
    BlockId body = self.current().add_block();
    self.add_item({ .kind = IF, .value = none, .first = body, .second = NO_BLOCK });
    return body;
}

// --- Exits ---

<* `break` or `continue`. An exit to the innermost loop or `switch`, or a `continue` to the innermost loop, is
   one branch. SPIR-V lets a branch leave only the innermost loop or `switch`, so a far exit stores its code
   in the exit slot and breaks; `leave_target` takes it further after each statement that it leaves. *>
fn void Lowerer.lower_exit(&self, Stmt stmt) {
    bool is_break = stmt.kind == BREAK;
    sz top = self.targets.len() - 1;
    sz position = self.exit_target(stmt);
    if (is_break ? position == top : self.only_switches_after(position)) {
        self.run_defers(self.targets[is_break ? top : position].mark);
        self.add_item({ .kind = is_break ? BREAK : CONTINUE });
    } else {
        self.run_defers(self.targets[top].mark);
        uint code = exit_code(position, is_break);
        self.store_slot(self.exit_slot, self.uint_constant(code));
        self.pending.push({ (uint)top, code });
        self.add_item({ .kind = BREAK });
    }
    self.terminated = true;
}

<* The position in `targets` of the loop or `switch` that `stmt` leaves. The checker found it. *>
fn sz Lowerer.exit_target(&self, Stmt stmt) {
    String label = stmt.label != syntax::NO_TOKEN ? self.tree().text(stmt.label) : "";
    for (sz position = self.targets.len() - 1; position >= 0; position--) {
        ExitTarget target = self.targets[position];
        if (label.len > 0) {
            if (target.label == label) return position;
        } else if (stmt.kind == BREAK || target.is_loop) {
            return position;
        }
    }
    unreachable("the checker accepts a 'break' or a 'continue' only inside its target");
}

fn bool Lowerer.only_switches_after(&self, sz position) {
    for (sz i = position + 1; i < self.targets.len(); i++) {
        if (self.targets[i].is_loop) return false;
    }
    return true;
}

<* The code of a far exit in the exit slot: never 0, which means "no exit". *>
fn uint exit_code(sz position, bool is_break) => (uint)position * 2 + (is_break ? 1 : 2);

fn void Lowerer.enter_target(&self, TokenIndex label, bool is_loop) {
    self.targets.push({
        .mark    = (uint)self.defers.len(),
        .label   = label != syntax::NO_TOKEN ? self.tree().text(label) : "",
        .is_loop = is_loop,
    });
}

<* End the innermost loop or `switch`, after its item. Each far exit that left it continues from here: an
   exit whose target is now near takes its branch, and the others break again. *>
fn void Lowerer.leave_target(&self) {
    uint position = (uint)self.targets.len() - 1;
    self.targets.pop()!!;
    List{uint} codes;
    codes.tinit();
    while (self.pending.len() > 0 && self.pending[^1].position == position) {
        uint code = self.pending.pop()!!.code;
        if (!array::contains(codes.array_view(), code)) codes.push(code);
    }
    if (codes.len() == 0) return;
    sz top = self.targets.len() - 1;
    ValueId value = self.load_slot(self.exit_slot);
    bool further = false;
    foreach (code : codes) {
        sz target = (sz)((code - 1) / 2);
        bool is_break = code % 2 == 1;
        if (is_break ? target != top : !self.only_switches_after(target)) {
            self.pending.push({ (uint)top, code });
            further = true;
            continue;
        }
        ValueId hit = self.binary(EQ, check::BOOL_TYPE, value, self.uint_constant(code));
        self.exit_branch(
            condition: hit,
            kind:      is_break ? ItemKind.BREAK : ItemKind.CONTINUE,
            mark:      self.targets[is_break ? top : target].mark,
            reset:     true,
        );
    }
    if (!further) return;
    ValueId leaving = self.binary(NE, check::BOOL_TYPE, value, self.uint_constant(0));
    self.exit_branch(
        condition: leaving,
        kind:      BREAK,
        mark:      self.targets[top].mark,
        reset:     false,
    );
}

<* `if (condition) { exit slot = 0; deferred statements; break or continue }`, with the reset only when the
   exit ends here. *>
fn void Lowerer.exit_branch(&self, ValueId condition, ItemKind kind, uint mark, bool reset) {
    BlockId then_block = self.current().add_block();
    self.add_item({ .kind = IF, .value = condition, .first = then_block, .second = NO_BLOCK });
    BlockId saved = self.block;
    self.block = then_block;
    self.terminated = false;
    if (reset) self.store_slot(self.exit_slot, self.uint_constant(0));
    self.run_defers(mark);
    self.add_item({ .kind = kind });
    self.block = saved;
    self.terminated = false;
}
