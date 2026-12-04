module c3slc::check;
import c3slc::syntax @public;

<* Check a read of the field `name` of a bitstruct. The field is the bits `low` to `high` of the backing
   integer, as in C3. A shader can read a field; a write is planned. *>
fn TypeId Checker.check_bit_field(&self, Context context, ExprId id, TypeId base, String name, SourceSpan span) {
    TypeInfo info = *self.types.get(base);
    SyntaxTree* tree = self.tree(info.decl.file);
    Decl* decl = tree.decl(info.decl.decl);
    Context decl_context = self.decl_context(info.decl);
    foreach (member_id : tree.ids(decl.members)) {
        Member member = *tree.member((MemberId)member_id);
        if (member.name == syntax::NO_TOKEN || tree.text(member.name) != name) continue;
        TypeId type = self.resolve_type(decl_context, member.type);
        if (type == POISON_TYPE) return POISON_TYPE;
        TypeKind kind = self.types.kind(self.types.flat(type));
        if (kind != INTEGER && kind != BOOL) {
            self.error(
                span, "c3sl reads a bitstruct field of an integer or bool type only, not '%s'", self.types.name(type));
            return POISON_TYPE;
        }
        ConstValue? low = self.check_constant(decl_context, member.value);
        if (catch low) return POISON_TYPE;
        ConstValue high = low;
        if (member.bit_high != syntax::NO_EXPR) {
            ConstValue? value = self.check_constant(decl_context, member.bit_high);
            if (catch value) return POISON_TYPE;
            high = value;
        }
        uint width = self.types.get(self.types.flat(info.element)).size * 8;
        if (low.kind != INT || high.kind != INT || low.integer < 0 || high.integer < low.integer ||
            high.integer >= width) {
            self.error(span, "the bits of '%s.%s' are not in the backing type", info.name, name);
            return POISON_TYPE;
        }
        ExprFacts* facts = self.facts(context.file, id);
        facts.ref = BIT_FIELD;
        facts.index = (uint)low.integer | (uint)high.integer << 8;
        facts.assignable = false;
        return type;
    }
    self.error(span, "'%s' has no field '%s'", info.name, name);
    return POISON_TYPE;
}
