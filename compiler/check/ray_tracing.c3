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
        if (self.ray_data_global(context, data, kind) == 0) return POISON_TYPE;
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

<* The module variable, as an index + 1, of the payload of `trace_ray` or the data of `execute_callable`.
   `data` is the address of a local variable, which becomes a module variable of the kind RAY_PAYLOAD or
   CALLABLE_DATA, or the pointer parameter of the incoming payload or the incoming callable data. 0 after an
   error. *>
fn uint Checker.ray_data_global(&self, Context context, ExprId data, RayFunction kind) {
    SyntaxTree* tree = self.tree(context.file);
    bool payload = kind == TRACE_RAY;
    bool address;
    ExprId name = self.ray_data_name(context.file, data, &address);
    ExprFacts facts = *self.facts(context.file, name);
    if (tree.expr(name).kind == NAME && facts.ref == LOCAL) {
        LocalInfo* local = self.locals.get_ref(facts.index);
        GlobalKind incoming = payload ? GlobalKind.INCOMING_RAY_PAYLOAD : GlobalKind.INCOMING_CALLABLE_DATA;
        GlobalKind own = payload ? GlobalKind.RAY_PAYLOAD : GlobalKind.CALLABLE_DATA;
        if (!address && local.global != 0 && self.globals[(sz)local.global - 1].kind == incoming) {
            return local.global;
        }
        if (address && !local.is_param && self.types.kind(local.type) != POINTER) {
            if (local.global == 0) {
                self.globals.push({
                    .symbol = self.functions[self.current.function].symbol,
                    .name   = local.name,
                    .type   = local.type,
                    .kind   = own,
                });
                local.global = (uint)self.globals.len();
            }
            if (self.globals[(sz)local.global - 1].kind == own) return local.global;
        }
    }
    self.error(
        self.expr_span(context.file, data), payload
            ? "the payload of 'trace_ray' is the address of a local variable, as in '&payload', or the incoming "
              "payload of the shader"
            : "the data of 'execute_callable' is the address of a local variable, as in '&data', or the incoming "
              "callable data of the shader");
    return 0;
}
