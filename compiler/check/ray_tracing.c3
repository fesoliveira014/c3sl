module c3slc::check;
import c3slc::syntax @public;

<* The built-in functions of the ray tracing stages (language, section 8.5). *>
enum RayFunction {
    TRACE_RAY,
    EXECUTE_CALLABLE,
    REPORT_HIT,
    IGNORE_INTERSECTION,
    TERMINATE_RAY,
}

fn bool ray_function_named(String name, RayFunction* kind) {
    switch (name) {
        case "trace_ray": *kind = TRACE_RAY;
        case "execute_callable": *kind = EXECUTE_CALLABLE;
        case "report_hit": *kind = REPORT_HIT;
        case "ignore_intersection": *kind = IGNORE_INTERSECTION;
        case "terminate_ray": *kind = TERMINATE_RAY;
        default: return false;
    }
    return true;
}

<* The parameter of `trace_ray` or `execute_callable` that takes the payload or the callable data. *>
fn uint ray_data_param(RayFunction kind) => kind == TRACE_RAY ? 7 : 1;

<* Check a call of a ray tracing built-in function. The payload of `trace_ray` and the data of
   `execute_callable` become module variables (`ray_data_global`). *>
fn TypeId Checker.check_ray_function(
    &self, Context context, ExprId id, uint function, RayFunction kind, uint[] args, SourceSpan span
) {
    bool args_valid = self.check_args(
        context:     context,
        call:        id,
        function:    function,
        args:        args,
        first_param: 0,
    );
    if (!args_valid) return POISON_TYPE;
    if (kind == TRACE_RAY || kind == EXECUTE_CALLABLE) {
        ExprId data = self.arg_for_param(context, args, ray_data_param(kind));
        if (!self.ray_data_global(context, data, kind)) return POISON_TYPE;
    }
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = RAY_FUNCTION;
    facts.function = function;
    facts.index = (uint)kind.ordinal;
    String name = self.symbols[self.functions[function].symbol].name;
    switch (kind) {
        case TRACE_RAY: self.note_stage_use(TRACE, name);
        case EXECUTE_CALLABLE: self.note_stage_use(CALL_CALLABLE, name);
        case REPORT_HIT: self.note_stage_use(INTERSECTION_ONLY, name);
        case IGNORE_INTERSECTION:
        case TERMINATE_RAY:
            self.note_stage_use(ANY_HIT_ONLY, name);
    }
    return self.functions[function].result;
}

<* A pointer argument of a call, for `resolve_ray_data`. `param` is the index in `Checker.params`. *>
struct PointerArg {
    uint caller;
    uint file;
    ExprId value;
    uint param;
}

<* The value of the argument for the parameter `param` of a call with the arguments `args`, which check_args
   accepted. *>
fn ExprId Checker.arg_for_param(&self, Context context, uint[] args, uint param) {
    SyntaxTree* tree = self.tree(context.file);
    foreach (position, arg : args) {
        Expr item = *tree.expr((ExprId)arg);
        if (item.kind == NAMED_ARG && self.facts(context.file, (ExprId)arg).index == param) return item.a;
        if (item.kind != NAMED_ARG && position == param) return (ExprId)arg;
    }
    unreachable("check_args accepted a call without the argument %d", param);
}

<* The name in the payload or callable data argument `data`, without parentheses and without `&`.
   `address` is true when the argument takes the address of the name. *>
fn ExprId Checker.ray_data_name(&self, uint file, ExprId data, bool* address) {
    SyntaxTree* tree = self.tree(file);
    ExprId value = data;
    while (tree.expr(value).kind == PAREN) value = tree.expr(value).a;
    Expr expr = *tree.expr(value);
    *address = expr.kind == UNARY && expr.op == AMP;
    ExprId name = *address ? expr.a : value;
    while (tree.expr(name).kind == PAREN) name = tree.expr(name).a;
    return name;
}

<* Check the payload argument of `trace_ray` or the data argument of `execute_callable` (language, section 8.5).
   `&x`, where `x` is a local variable, makes `x` a module variable of the kind RAY_PAYLOAD or CALLABLE_DATA.
   The incoming payload or callable data of the shader is also an argument. A pointer parameter becomes ray data
   of the function: `resolve_ray_data` follows it to the callers. The lowering checks the target of another local
   pointer. Return false after an error. *>
fn bool Checker.ray_data_global(&self, Context context, ExprId data, RayFunction kind) {
    GlobalKind own = kind == TRACE_RAY ? GlobalKind.RAY_PAYLOAD : GlobalKind.CALLABLE_DATA;
    switch (self.mark_ray_data(context.file, self.current.function, data, own)) {
        case MARKED:
        case LATER:
            return true;
        case CONFLICT:
            self.error(
                self.expr_span(context.file, data), "a variable or a pointer is a payload or callable data, not both");
        case NOT_DATA:
            self.error(
                self.expr_span(context.file, data), kind == TRACE_RAY
                    ? "the payload of 'trace_ray' is the address of a local variable, as in '&payload', or a "
                      "pointer to a payload"
                    : "the data of 'execute_callable' is the address of a local variable, as in '&data', or a "
                      "pointer to callable data");
    }
    return false;
}

<* The result of `mark_ray_data`. LATER: a local pointer, whose target the lowering checks. *>
enum RayDataMark {
    MARKED,
    LATER,
    CONFLICT,
    NOT_DATA,
}

<* Mark the target of the argument `data` of a call in `function` as ray data of the kind `own`: a local
   variable becomes a module variable, and a pointer parameter becomes a ray data parameter. *>
fn RayDataMark Checker.mark_ray_data(&self, uint file, uint function, ExprId data, GlobalKind own) {
    bool address;
    ExprId name = self.ray_data_name(file, data, &address);
    if (self.tree(file).expr(name).kind != NAME) return NOT_DATA;
    ExprFacts facts = *self.facts(file, name);
    if (facts.ref != LOCAL) return NOT_DATA;
    LocalInfo* local = self.locals.get_ref(facts.index);
    bool pointer = self.types.kind(local.type) == POINTER;
    if (address) {
        if (local.is_param || pointer) return NOT_DATA;
        if (local.global == 0) {
            self.globals.push({
                .symbol = self.functions[function].symbol,
                .name   = local.name,
                .type   = local.type,
                .kind   = own,
            });
            local.global = (uint)self.globals.len();
        }
        return self.globals[(sz)local.global - 1].kind == own ? MARKED : CONFLICT;
    }
    if (!pointer) return NOT_DATA;
    if (!local.is_param) return LATER;
    ParamInfo* param = self.param_of_local(function, local.name);
    if (param.role == RAY_DATA) {
        GlobalKind incoming = own == RAY_PAYLOAD ? GlobalKind.INCOMING_RAY_PAYLOAD : GlobalKind.INCOMING_CALLABLE_DATA;
        return self.globals[(sz)param.global - 1].kind == incoming ? MARKED : CONFLICT;
    }
    if (param.ray_data && param.ray_data_kind != own) return CONFLICT;
    param.ray_data = true;
    param.ray_data_kind = own;
    return MARKED;
}

fn ParamInfo* Checker.param_of_local(&self, uint function, String name) {
    FunctionInfo info = self.functions[function];
    foreach (&param : self.params.array_view()[info.params_start:info.params_count]) {
        if (param.name == name) return param;
    }
    unreachable("the local parameter '%s' has no parameter", name);
}

<* Follow the ray data parameters to the callers, until no parameter changes: an argument for a ray data
   parameter is ray data of the caller too (language, section 8.5). *>
fn void Checker.resolve_ray_data(&self) {
    bool changed = true;
    while (changed) {
        changed = false;
        foreach (arg : self.pointer_args) {
            ParamInfo param = self.params[(sz)arg.param];
            if (!param.ray_data) continue;
            FactsRedirect saved = self.use_facts(arg.caller);
            bool address;
            ExprId name = self.ray_data_name(arg.file, arg.value, &address);
            ExprFacts facts = *self.facts(arg.file, name);
            bool was_data = false;
            if (!address && facts.ref == LOCAL && self.locals[facts.index].is_param) {
                was_data = self.param_of_local(arg.caller, self.locals[facts.index].name).ray_data;
            }
            RayDataMark mark = self.mark_ray_data(arg.file, arg.caller, arg.value, param.ray_data_kind);
            SourceSpan span = self.expr_span(arg.file, arg.value);
            if (mark == CONFLICT) self.error(span, "a variable or a pointer is a payload or callable data, not both");
            if (mark == NOT_DATA) {
                self.error(
                    span, "the parameter '%s' goes to '%s', so the argument is the address of a whole local variable "
                    "or a pointer to %s", param.name,
                    param.ray_data_kind == RAY_PAYLOAD ? "trace_ray" : "execute_callable",
                    param.ray_data_kind == RAY_PAYLOAD ? "a payload" : "callable data");
            }
            if (mark == MARKED && !address && !was_data && facts.ref == LOCAL && self.locals[facts.index].is_param) {
                changed = changed || self.param_of_local(arg.caller, self.locals[facts.index].name).ray_data;
            }
            self.restore_facts(saved);
        }
    }
}
