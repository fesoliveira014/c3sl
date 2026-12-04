module c3slc::check;
import c3slc::syntax @public;

<* The built-in methods of `RayQuery` (language, section 8.6). The support library declares their
   signatures. A CANDIDATE_ method reads the candidate intersection, and a COMMITTED_ method reads the
   committed one. The SPIR-V writer depends on the order: the CANDIDATE_ methods from CANDIDATE_TYPE, then
   the COMMITTED_ methods from COMMITTED_TYPE. The _TO_ methods return the 4x3 matrix of SPIR-V as a
   `Mat4f` whose fourth row is (0, 0, 0, 1). *>
enum RayQueryMethod {
    INIT,
    PROCEED,
    TERMINATE,
    GENERATE_INTERSECTION,
    CONFIRM_INTERSECTION,
    FLAGS,
    T_MIN,
    WORLD_RAY_ORIGIN,
    WORLD_RAY_DIRECTION,
    CANDIDATE_AABB_OPAQUE,
    CANDIDATE_TYPE,
    CANDIDATE_T,
    CANDIDATE_INSTANCE_CUSTOM_INDEX,
    CANDIDATE_INSTANCE_ID,
    CANDIDATE_INSTANCE_SBT_OFFSET,
    CANDIDATE_GEOMETRY_INDEX,
    CANDIDATE_PRIMITIVE_INDEX,
    CANDIDATE_BARYCENTRICS,
    CANDIDATE_FRONT_FACE,
    CANDIDATE_OBJECT_RAY_ORIGIN,
    CANDIDATE_OBJECT_RAY_DIRECTION,
    CANDIDATE_OBJECT_TO_WORLD,
    CANDIDATE_WORLD_TO_OBJECT,
    COMMITTED_TYPE,
    COMMITTED_T,
    COMMITTED_INSTANCE_CUSTOM_INDEX,
    COMMITTED_INSTANCE_ID,
    COMMITTED_INSTANCE_SBT_OFFSET,
    COMMITTED_GEOMETRY_INDEX,
    COMMITTED_PRIMITIVE_INDEX,
    COMMITTED_BARYCENTRICS,
    COMMITTED_FRONT_FACE,
    COMMITTED_OBJECT_RAY_ORIGIN,
    COMMITTED_OBJECT_RAY_DIRECTION,
    COMMITTED_OBJECT_TO_WORLD,
    COMMITTED_WORLD_TO_OBJECT,
}

fn bool ray_query_method_named(String name, RayQueryMethod* method) {
    String upper = name.to_upper_tcopy();
    foreach (index, known : RayQueryMethod::names) {
        if (known == upper) {
            *method = RayQueryMethod::from_ordinal(index);
            return true;
        }
    }
    return false;
}

<* Check a call of a method of a ray query, such as `query.proceed()`. The receiver is a `RayQuery` local
   or a pointer to one; `query` is the `RayQuery` type. *>
fn TypeId Checker.check_ray_query_method(
    &self, Context context, ExprId id, Expr expr, TypeId query, String name, SourceSpan span
) {
    RayQueryMethod method;
    uint? symbol = self.method_symbol(query, name);
    if (catch symbol) {
        self.error(span, "'RayQuery' has no method '%s'", name);
        return POISON_TYPE;
    }
    if (!ray_query_method_named(name, &method)) unreachable("the support library declares '%s'", name);
    uint function = self.function_of(symbol, POISON_TYPE);
    bool args_valid = self.check_args(
        context:     context,
        call:        id,
        function:    function,
        args:        self.tree(context.file).ids(expr.list),
        first_param: 1,
    );
    if (!args_valid) return POISON_TYPE;
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = RAY_QUERY_METHOD;
    facts.function = function;
    facts.index = (uint)method.ordinal;
    return self.functions[function].result;
}
