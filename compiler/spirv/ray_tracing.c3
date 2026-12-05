module c3slc::spirv;
import std::collections::list;
import c3slc::check @public, c3slc::ir @public;

<* The capability and the extension of the ray tracing stages and their instructions (language, section 8.5).
   *>
fn void Writer.use_ray_tracing(&self) {
    self.add_capability(CAPABILITY_RAY_TRACING_KHR);
    self.add_extension("SPV_KHR_ray_tracing");
}

fn uint ray_tracing_model(Stage stage) {
    switch (stage) {
        case RAY_GENERATION: return EXECUTION_MODEL_RAY_GENERATION_KHR;
        case MISS: return EXECUTION_MODEL_MISS_KHR;
        case CLOSEST_HIT: return EXECUTION_MODEL_CLOSEST_HIT_KHR;
        case ANY_HIT: return EXECUTION_MODEL_ANY_HIT_KHR;
        case INTERSECTION: return EXECUTION_MODEL_INTERSECTION_KHR;
        case CALLABLE: return EXECUTION_MODEL_CALLABLE_KHR;
        default: unreachable("not a ray tracing stage");
    }
}

<* A ray tracing built-in function. The arguments of `trace_ray` are in the order of its parameters: the
   acceleration structure, the flags, the cull mask, the origin, the minimum distance, the direction, the
   maximum distance, the binding table offset and stride, and the miss index. OpTraceRayKHR takes the table
   values before the ray. `ignore_intersection` and `terminate_ray` end the block, so a new block follows them,
   as after `discard`. *>
fn uint Writer.ray_function(&self, Inst* inst, uint[] args) {
    List{uint} operands;
    operands.tinit();
    foreach (arg : args) operands.push(self.value((ValueId)arg));
    switch (RayFunction::from_ordinal(inst.a)) {
        case TRACE_RAY:
            uint[] values = operands.array_view();
            uint[11] trace = {
                values[0], values[1], values[2], values[7], values[8], values[9], values[3], values[4], values[5],
                values[6], self.global_variable(inst.b),
            };
            emit(&self.code, OP_TRACE_RAY_KHR, &trace);
        case EXECUTE_CALLABLE:
            emit(&self.code, OP_EXECUTE_CALLABLE_KHR, { operands[0], self.global_variable(inst.b) });
        case REPORT_HIT:
            return self.op(OP_REPORT_INTERSECTION_KHR, self.type_id(inst.type), operands.array_view());
        case IGNORE_INTERSECTION:
            emit(&self.code, OP_IGNORE_INTERSECTION_KHR, {});
            self.label(self.new_id());
        case TERMINATE_RAY:
            emit(&self.code, OP_TERMINATE_RAY_KHR, {});
            self.label(self.new_id());
    }
    return 0;
}
