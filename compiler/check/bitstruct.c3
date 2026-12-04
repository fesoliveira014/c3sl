module c3slc::check;
import std::collections::list;
import c3slc::syntax @public;

<* One field of a bitstruct: its type, and its bits as in `ExprFacts.index` of a BIT_FIELD (the low bit in bits 0
   to 7, the high bit in bits 8 to 15). `type` is POISON_TYPE after an error. *>
struct BitField {
    TypeId type;
    uint bits;
}

<* Check the field `name` of a bitstruct. The field is the bits `low` to `high` of the backing integer, as in
   C3. A field can be written when the bitstruct can (`assignable`), but it has no address. A field of a
   constant is a constant. *>
fn TypeId Checker.check_bit_field(
    &self,
    Context context,
    ExprId id,
    TypeId base,
    String name,
    SourceSpan span,
    bool assignable,
) {
    int index = self.bit_field_index(base, name);
    if (index < 0) {
        self.error(span, "'%s' has no field '%s'", self.types.name(base), name);
        return POISON_TYPE;
    }
    BitField field = self.bit_field_at(base, (uint)index, span);
    if (field.type == POISON_TYPE) return POISON_TYPE;
    ExprFacts* facts = self.facts(context.file, id);
    facts.ref = BIT_FIELD;
    facts.index = field.bits;
    facts.assignable = assignable;
    ConstValue* whole = self.constant_of(context.file, self.tree(context.file).expr(id).a);
    if (whole && whole.kind == INT) {
        self.facts(context.file, id).constant = self.add_constant(self.bits_value(whole.integer, field));
    }
    return field.type;
}

<* The position of the field `name` among the fields of the bitstruct `type`, or -1. *>
fn int Checker.bit_field_index(&self, TypeId type, String name) {
    TypeInfo info = *self.types.get(type);
    SyntaxTree* tree = self.tree(info.decl.file);
    foreach (index, member_id : tree.ids(tree.decl(info.decl.decl).members)) {
        Member member = *tree.member((MemberId)member_id);
        if (member.name != syntax::NO_TOKEN && tree.text(member.name) == name) return (int)index;
    }
    return -1;
}

fn uint Checker.bit_field_count(&self, TypeId type) {
    TypeInfo info = *self.types.get(type);
    return self.tree(info.decl.file).decl(info.decl.decl).members.count;
}

<* The field at `index` of the bitstruct `type`. c3sl has fields of an integer or a bool type only. *>
fn BitField Checker.bit_field_at(&self, TypeId type, uint index, SourceSpan span) {
    TypeInfo info = *self.types.get(type);
    SyntaxTree* tree = self.tree(info.decl.file);
    Context decl_context = self.decl_context(info.decl);
    Member member = *tree.member((MemberId)tree.ids(tree.decl(info.decl.decl).members)[index]);
    String name = tree.text(member.name);
    TypeId field_type = self.resolve_type(decl_context, member.type);
    if (field_type == POISON_TYPE) return { .type = POISON_TYPE };
    TypeKind kind = self.types.kind(self.types.flat(field_type));
    if (kind != INTEGER && kind != BOOL) {
        self.error(
            span, "c3sl has bitstruct fields of an integer or bool type only, not '%s'", self.types.name(field_type));
        return { .type = POISON_TYPE };
    }
    ConstValue? low = self.check_constant(decl_context, member.value);
    if (catch low) return { .type = POISON_TYPE };
    ConstValue high = low;
    if (member.bit_high != syntax::NO_EXPR) {
        ConstValue? value = self.check_constant(decl_context, member.bit_high);
        if (catch value) return { .type = POISON_TYPE };
        high = value;
    }
    uint width = self.types.get(self.types.flat(info.element)).size * 8;
    if (low.kind != INT || high.kind != INT || low.integer < 0 || high.integer < low.integer ||
        high.integer >= width) {
        self.error(span, "the bits of '%s.%s' are not in the backing type", info.name, name);
        return { .type = POISON_TYPE };
    }
    return { .type = field_type, .bits = (uint)low.integer | (uint)high.integer << 8 };
}

<* Check each field of the bitstruct `type` at its declaration. As in C3, two fields can share bits only when
   the bitstruct has `@overlap`. c3sl has no `@bigendian` bitstruct. *>
fn bool Checker.check_bit_fields(&self, TypeId type) {
    TypeInfo info = *self.types.get(type);
    SyntaxTree* tree = self.tree(info.decl.file);
    Decl* decl = tree.decl(info.decl.decl);
    foreach (id : tree.ids(decl.attributes)) {
        TokenIndex name = tree.attribute((AttrId)id).name.last;
        if (tree.text(name) == "@bigendian") {
            self.error(tree.span(name), "c3sl does not support '@bigendian' bitstructs");
            return false;
        }
    }
    AttributeSet attributes = self.read_attributes(self.decl_context(info.decl), decl.attributes);
    uint[] members = tree.ids(decl.members);
    List{BitField} fields;
    fields.tinit();
    bool ok = true;
    foreach (index, member_id : members) {
        SourceSpan span = tree.span(tree.member((MemberId)member_id).name);
        BitField field = self.bit_field_at(type, (uint)index, span);
        fields.push(field);
        if (field.type == POISON_TYPE) {
            ok = false;
            continue;
        }
        if (attributes.overlap) continue;
        foreach (before, other : fields.array_view()[:index]) {
            if (other.type == POISON_TYPE) continue;
            bool apart = (field.bits >> 8) < (other.bits & 0xff) || (other.bits >> 8) < (field.bits & 0xff);
            if (apart) continue;
            String other_name = tree.text(tree.member((MemberId)members[before]).name);
            self.error(
                span, "the bits of '%s.%s' overlap the bits of '%s'; as in C3, add '@overlap' to the bitstruct "
                "when this is intended", info.name, tree.text(tree.member((MemberId)member_id).name), other_name);
            ok = false;
            break;
        }
    }
    return ok;
}

<* The value of `field` in the backing integer `whole`. *>
fn ConstValue Checker.bits_value(&self, int128 whole, BitField field) {
    uint low = field.bits & 0xff;
    uint width = ((field.bits >> 8) & 0xff) - low + 1;
    int128 value = (whole >> low) & (((int128)1 << width) - 1);
    if (field.type == BOOL_TYPE) return bool_value(value != 0);
    if (self.types.get(self.types.flat(field.type)).is_signed && value >= (int128)1 << (width - 1)) {
        value -= (int128)1 << width;
    }
    return int_value(value);
}

<* A value for `field` that is a constant must fit in the bits of the field, as in C3. *>
fn void Checker.check_bits_constant(&self, uint file, ExprId value, BitField field) {
    ConstValue* constant = self.constant_of(file, value);
    if (!constant || constant.kind != INT) return;
    uint width = ((field.bits >> 8) & 0xff) - (field.bits & 0xff) + 1;
    if (width >= 64) return;
    int128 low = 0;
    int128 high = (int128)1 << width;
    if (self.types.get(self.types.flat(field.type)).is_signed) {
        low = -((int128)1 << (width - 1));
        high = (int128)1 << (width - 1);
    }
    if (constant.integer < low || constant.integer >= high) {
        self.error(
            self.expr_span(file, value), "the constant does not fit in the %d bits of the bitstruct field", width);
    }
}

<* An initializer list for the bitstruct `type`, as in C3: each field in order, or `.field = value`, or `.field`
   for a bool field that is true. A field that the list does not name is zero. When each value is a constant,
   the list is a constant of the backing integer. *>
fn bool Checker.check_bitstruct_init(&self, Context context, ExprId id, TypeId type, uint[] elements, SourceSpan span) {
    SyntaxTree* tree = self.tree(context.file);
    uint count = self.bit_field_count(type);
    bool named = elements.len > 0 && tree.expr((ExprId)elements[0]).kind == DESIGNATOR;
    if (!named && elements.len != 0 && elements.len != count) {
        self.error(span, "'%s' has %d fields, but the list has %d; as in C3, a list without names gives each field",
            self.types.name(type), count, elements.len);
        return false;
    }
    List{uint} seen;
    seen.tinit();
    int128 folded = 0;
    bool constant = true;
    foreach (position, element : elements) {
        Expr item = *tree.expr((ExprId)element);
        if (item.kind == INDEX_DESIGNATOR) {
            self.error(tree.span(item.token), "a bitstruct has no index; use '.field = value'");
            return false;
        }
        uint index = (uint)position;
        ExprId value = (ExprId)element;
        if (item.kind == DESIGNATOR) {
            String name = tree.text(item.token);
            int found = self.bit_field_index(type, name);
            if (found < 0) {
                self.error(tree.span(item.token), "'%s' has no field '%s'", self.types.name(type), name);
                return false;
            }
            index = (uint)found;
            value = item.a;
        }
        if (seen.contains(index)) {
            self.error(self.expr_span(context.file, (ExprId)element), "this field is set twice in the list");
            return false;
        }
        seen.push(index);
        BitField field = self.bit_field_at(type, index, span);
        if (field.type == POISON_TYPE) return false;
        ConstValue field_value = bool_value(true);
        if (item.kind == DESIGNATOR) {
            *self.facts(context.file, (ExprId)element) = {
                .ref    = BIT_FIELD,
                .index  = field.bits,
                .type   = field.type,
                .target = field.type,
            };
            if (value == syntax::NO_EXPR && field.type != BOOL_TYPE) {
                self.error(tree.span(item.token), "'.%s' without a value needs a bool field", tree.text(item.token));
                return false;
            }
            if (value != syntax::NO_EXPR) {
                Expr inner = *tree.expr(value);
                if (inner.kind == DESIGNATOR || inner.kind == INDEX_DESIGNATOR) {
                    self.error(tree.span(item.token), "a bitstruct field has no nested designator");
                    return false;
                }
            }
        }
        if (value != syntax::NO_EXPR) {
            if (self.check_expr(context, value, field.type) == POISON_TYPE) return false;
            if (!self.convert(context, value, field.type)) return false;
            self.check_bits_constant(context.file, value, field);
            ConstValue* found = self.constant_of(context.file, value);
            if (!found) {
                constant = false;
                continue;
            }
            field_value = self.convert_value(*found, self.facts(context.file, value).type, field.type);
        }
        int128 raw = field_value.kind == BOOL ? (field_value.boolean ? 1 : 0) : field_value.integer;
        uint low = field.bits & 0xff;
        uint width = ((field.bits >> 8) & 0xff) - low + 1;
        folded |= (raw & (((int128)1 << width) - 1)) << low;
    }
    if (constant) self.facts(context.file, id).constant = self.add_constant(int_value(folded));
    return true;
}
