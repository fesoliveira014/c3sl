module c3slc::spirv;
import std::collections::list;
import c3slc::check @public, c3slc::ir @public;

<* Use the extension SPV_KHR_ray_query and its capability. *>
fn void Writer.use_ray_query(&self) {
    self.add_capability(CAPABILITY_RAY_QUERY_KHR);
    self.add_extension("SPV_KHR_ray_query");
}

<* A method of a ray query (language, section 8.6). `args` holds the pointer to the ray query, then the
   arguments. A method that reads an intersection passes `RayQueryCandidateIntersectionKHR` or
   `RayQueryCommittedIntersectionKHR` as a constant. *>
fn uint Writer.ray_query_method(&self, Inst* inst, uint[] args) {
    List{uint} operands;
    operands.tinit();
    foreach (arg : args) operands.push(self.value((ValueId)arg));
    RayQueryMethod method = RayQueryMethod::from_ordinal(inst.a);
    ushort op;
    switch (method) {
        case INIT:
            emit(&self.code, OP_RAY_QUERY_INITIALIZE_KHR, operands.array_view());
            return 0;
        case TERMINATE:
            emit(&self.code, OP_RAY_QUERY_TERMINATE_KHR, operands.array_view());
            return 0;
        case GENERATE_INTERSECTION:
            emit(&self.code, OP_RAY_QUERY_GENERATE_INTERSECTION_KHR, operands.array_view());
            return 0;
        case CONFIRM_INTERSECTION:
            emit(&self.code, OP_RAY_QUERY_CONFIRM_INTERSECTION_KHR, operands.array_view());
            return 0;
        case PROCEED: op = OP_RAY_QUERY_PROCEED_KHR;
        case FLAGS: op = OP_RAY_QUERY_GET_RAY_FLAGS_KHR;
        case T_MIN: op = OP_RAY_QUERY_GET_RAY_T_MIN_KHR;
        case WORLD_RAY_ORIGIN: op = OP_RAY_QUERY_GET_WORLD_RAY_ORIGIN_KHR;
        case WORLD_RAY_DIRECTION: op = OP_RAY_QUERY_GET_WORLD_RAY_DIRECTION_KHR;
        case CANDIDATE_AABB_OPAQUE: op = OP_RAY_QUERY_GET_INTERSECTION_CANDIDATE_AABB_OPAQUE_KHR;
        case CANDIDATE_TYPE:
        case COMMITTED_TYPE: op = OP_RAY_QUERY_GET_INTERSECTION_TYPE_KHR;
        case CANDIDATE_T:
        case COMMITTED_T: op = OP_RAY_QUERY_GET_INTERSECTION_T_KHR;
        case CANDIDATE_INSTANCE_CUSTOM_INDEX:
        case COMMITTED_INSTANCE_CUSTOM_INDEX: op = OP_RAY_QUERY_GET_INTERSECTION_INSTANCE_CUSTOM_INDEX_KHR;
        case CANDIDATE_INSTANCE_ID:
        case COMMITTED_INSTANCE_ID: op = OP_RAY_QUERY_GET_INTERSECTION_INSTANCE_ID_KHR;
        case CANDIDATE_INSTANCE_SBT_OFFSET:
        case COMMITTED_INSTANCE_SBT_OFFSET: op = OP_RAY_QUERY_GET_INTERSECTION_INSTANCE_SBT_OFFSET_KHR;
        case CANDIDATE_GEOMETRY_INDEX:
        case COMMITTED_GEOMETRY_INDEX: op = OP_RAY_QUERY_GET_INTERSECTION_GEOMETRY_INDEX_KHR;
        case CANDIDATE_PRIMITIVE_INDEX:
        case COMMITTED_PRIMITIVE_INDEX: op = OP_RAY_QUERY_GET_INTERSECTION_PRIMITIVE_INDEX_KHR;
        case CANDIDATE_BARYCENTRICS:
        case COMMITTED_BARYCENTRICS: op = OP_RAY_QUERY_GET_INTERSECTION_BARYCENTRICS_KHR;
        case CANDIDATE_FRONT_FACE:
        case COMMITTED_FRONT_FACE: op = OP_RAY_QUERY_GET_INTERSECTION_FRONT_FACE_KHR;
        case CANDIDATE_OBJECT_RAY_ORIGIN:
        case COMMITTED_OBJECT_RAY_ORIGIN: op = OP_RAY_QUERY_GET_INTERSECTION_OBJECT_RAY_ORIGIN_KHR;
        case CANDIDATE_OBJECT_RAY_DIRECTION:
        case COMMITTED_OBJECT_RAY_DIRECTION: op = OP_RAY_QUERY_GET_INTERSECTION_OBJECT_RAY_DIRECTION_KHR;
        case CANDIDATE_OBJECT_TO_WORLD:
        case COMMITTED_OBJECT_TO_WORLD: op = OP_RAY_QUERY_GET_INTERSECTION_OBJECT_TO_WORLD_KHR;
        case CANDIDATE_WORLD_TO_OBJECT:
        case COMMITTED_WORLD_TO_OBJECT: op = OP_RAY_QUERY_GET_INTERSECTION_WORLD_TO_OBJECT_KHR;
    }
    if (method.ordinal >= RayQueryMethod.COMMITTED_TYPE.ordinal) {
        operands.push(self.uint_constant(RAY_QUERY_COMMITTED_INTERSECTION_KHR));
    } else if (method.ordinal >= RayQueryMethod.CANDIDATE_TYPE.ordinal) {
        operands.push(self.uint_constant(RAY_QUERY_CANDIDATE_INTERSECTION_KHR));
    }
    if (inst.type == self.types.matrix(check::FLOAT_TYPE, 4)) {
        return self.affine_matrix(self.op(op, self.matrix_4x3_id(), operands.array_view()));
    }
    return self.op(op, self.type_id(inst.type), operands.array_view());
}

<* The SPIR-V type of the object-to-world and world-to-object matrices: 4 columns of 3 floats. *>
fn uint Writer.matrix_4x3_id(&self) {
    if (self.matrix_4x3 != 0) return self.matrix_4x3;
    uint column = self.type_id(self.types.vector(check::FLOAT_TYPE, 3));
    self.matrix_4x3 = self.new_id();
    emit(&self.globals, OP_TYPE_MATRIX, { self.matrix_4x3, column, 4 });
    return self.matrix_4x3;
}

<* The `Mat4f` of the 4x3 matrix `value`: each column gets a fourth element, 0 for the first three columns and
   1 for the last, so the fourth row is (0, 0, 0, 1) (language, section 8.5). *>
fn uint Writer.affine_matrix(&self, uint value) {
    TypeId column_type = self.types.vector(check::FLOAT_TYPE, 3);
    TypeId wide_type = self.types.vector(check::FLOAT_TYPE, 4);
    uint[4] columns;
    for (uint i = 0; i < 4; i++) {
        uint column = self.op(OP_COMPOSITE_EXTRACT, self.type_id(column_type), { value, i });
        uint w = self.constant_id(check::FLOAT_TYPE, check::float_value(i == 3 ? 1.0 : 0.0));
        columns[i] = self.op(OP_COMPOSITE_CONSTRUCT, self.type_id(wide_type), { column, w });
    }
    return self.op(OP_COMPOSITE_CONSTRUCT, self.type_id(self.types.matrix(check::FLOAT_TYPE, 4)), &columns);
}
