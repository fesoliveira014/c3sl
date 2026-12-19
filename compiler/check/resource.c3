module c3slc::check;
import std::collections::list;
import c3slc::syntax @public;

<* The built-in methods of the resource types. The support library declares their signatures. ATOMIC is the
   atomic methods of the image types; `ExprFacts.index` has their AtomicKind in bits 8 to 15. *>
enum ResourceMethod {
    SAMPLE,
    SAMPLE_LOD,
    SAMPLE_COMPARE,
    SAMPLE_COMPARE_LOD,
    FETCH,
    SIZE,
    LOAD,
    STORE,
    ATOMIC,
    GATHER,
    GATHER_OFFSET,
    GATHER_COMPARE,
    SAMPLE_GRAD,
    SAMPLE_BIAS,
    SAMPLE_OFFSET,
    SAMPLE_LOD_OFFSET,
    LEVELS,
    SAMPLES,
    QUERY_LOD,
}

<* Whether sampling compares a depth value with a reference. *>
fn bool ResourceMethod.is_comparison(self) {
    return self == SAMPLE_COMPARE || self == SAMPLE_COMPARE_LOD || self == GATHER_COMPARE;
}

<* The AtomicKind of an atomic method of an image, such as `atomic_add`. False for another name. *>
fn bool image_atomic_named(String name, AtomicKind* kind) {
    switch (name) {
        case "atomic_add": *kind = ADD;
        case "atomic_sub": *kind = SUB;
        case "atomic_min": *kind = MIN;
        case "atomic_max": *kind = MAX;
        case "atomic_and": *kind = AND;
        case "atomic_or": *kind = OR;
        case "atomic_xor": *kind = XOR;
        case "atomic_exchange": *kind = EXCHANGE;
        case "atomic_compare_exchange": *kind = COMPARE_EXCHANGE;
        default: return false;
    }
    return true;
}

fn ResourceKind resource_named(String name) {
    switch (name) {
        case "Sampler": return SAMPLER;
        case "AccelerationStructure": return ACCELERATION_STRUCTURE;
        case "Texture2d": return TEXTURE_2D;
        case "Texture3d": return TEXTURE_3D;
        case "TextureCube": return TEXTURE_CUBE;
        case "Texture2dMs": return TEXTURE_2D_MS;
        case "Image2d": return IMAGE_2D;
        case "Image3d": return IMAGE_3D;
        case "Texture2dArray": return TEXTURE_2D_ARRAY;
        case "TextureCubeArray": return TEXTURE_CUBE_ARRAY;
        case "Image2dArray": return IMAGE_2D_ARRAY;
        case "TextureBuffer": return TEXTURE_BUFFER;
        case "ImageBuffer": return IMAGE_BUFFER;
        case "InputAttachment": return INPUT_ATTACHMENT;
        case "InputAttachmentMs": return INPUT_ATTACHMENT_MS;
        default: return NONE;
    }
}

<* The resource type of `type`: the type itself, or the element of an array of resources. POISON_TYPE when
   it is neither. *>
fn TypeId TypeTable.resource_of(&self, TypeId type) {
    TypeInfo* info = self.get(type);
    if (info.kind == RESOURCE) return type;
    if (info.kind == ARRAY && self.kind(info.element) == RESOURCE) return info.element;
    return POISON_TYPE;
}

fn bool Checker.holds_resource(&self, TypeId type) {
    TypeInfo info = *self.types.get(type);
    switch (info.kind) {
        case RESOURCE:
            return true;
        case ARRAY:
        case POINTER:
            return self.holds_resource(info.element);
        case STRUCT:
            if (!self.complete(type)) return false;
            foreach (member : self.types.members_of(type)) {
                if (self.holds_resource(member.type)) return true;
            }
            return false;
        default:
            return false;
    }
}

<* Read a module variable with `@Binding(set, binding)`: a resource, or an array of resources (language,
   section 9), with `@Format` on a storage image and `@AttachmentIndex` on an input attachment. The result is
   an index + 1 into `globals`, or 0 after an error. *>
fn uint Checker.read_resource_global(&self, uint symbol, Decl decl, AttributeSet attributes, SourceSpan span) {
    Context context = self.decl_context(self.symbols[symbol].decl);
    String name = self.symbols[symbol].name;
    Tag* binding = self.find_tag(attributes, "c3sl.binding");
    Tag* format = self.find_tag(attributes, "c3sl.format");
    Tag* attachment = self.find_tag(attributes, "c3sl.attachment_index");
    if (decl.flags.is_tlocal) {
        self.error(span, "the resource '%s' cannot be 'tlocal'", name);
        return 0;
    }
    if (decl.type == syntax::NO_TYPE) {
        self.error(span, "the resource '%s' needs a type", name);
        return 0;
    }
    TypeId type = self.resolve_type(context, decl.type);
    if (type == POISON_TYPE) return 0;
    TypeId resource = self.types.resource_of(type);
    if (resource == POISON_TYPE) {
        self.error(
            span, "'@Binding' is for a resource or an array of resources, not '%s'; data goes through a 'GpuPtr'",
            self.types.name(type));
        return 0;
    }
    TypeInfo info = *self.types.get(resource);
    if (info.element != VOID_TYPE) {
        TypeId texel = self.types.flat(info.element);
        if (texel != FLOAT_TYPE && texel != INT_TYPE && texel != UINT_TYPE) {
            self.error(span, "the texel type of '%s' is 'float', 'int', or 'uint'", info.name);
            return 0;
        }
    }
    if (format) {
        TypeId formatted = self.formatted_image(resource, format);
        if (formatted == POISON_TYPE) return 0;
        TypeInfo outer = *self.types.get(type);
        type = outer.kind == ARRAY ? self.types.array(formatted, outer.length) : formatted;
    }
    if (decl.value != syntax::NO_EXPR) {
        self.error(self.expr_span(context.file, decl.value), "a resource cannot have an initializer");
        return 0;
    }
    uint attachment_index = 0;
    if (info.resource.is_input_attachment()) {
        if (!attachment) {
            self.error(span, "the input attachment '%s' needs '@AttachmentIndex(index)'", name);
            return 0;
        }
        ConstValue value = attachment.value;
        if (value.kind != INT || value.integer < 0 || value.integer > uint::max) {
            self.error(attachment.span, "'@AttachmentIndex(index)' needs an integer of 0 or more");
            return 0;
        }
        attachment_index = (uint)value.integer;
    } else if (attachment) {
        self.error(attachment.span, "'@AttachmentIndex' is for an input attachment, not '%s'", info.name);
        return 0;
    }
    uint[2] numbers;
    if (!self.binding_numbers(binding, &numbers)) return 0;
    self.globals.push({
        .symbol  = symbol,
        .name    = name,
        .type    = type,
        .kind    = RESOURCE,
        .attachment_index = attachment_index,
        .set     = numbers[0],
        .binding = numbers[1],
        .access  = self.access_flags(attributes),
        .span    = span,
    });
    return (uint)self.globals.len();
}

<* The storage image type `image` with the format of the `@Format` tag `format`. The format must have the
   numeric type of the texel type (VUID-StandaloneSpirv-Image-04965). POISON_TYPE after an error. *>
fn TypeId Checker.formatted_image(&self, TypeId image, Tag* format) {
    TypeInfo info = *self.types.get(image);
    if (!info.resource.is_image()) {
        self.error(
            format.span, "'@Format' is for a storage image, not '%s': a sampler reads a texture of any format",
            info.name);
        return POISON_TYPE;
    }
    if (format.value.kind != STRING) {
        self.error(format.span, "'@Format' takes the name of a format, as in '@Format(\"rgba8\")'");
        return POISON_TYPE;
    }
    foreach (entry : IMAGE_FORMATS) {
        if (entry.name != format.value.text) continue;
        if (entry.texel != self.types.flat(info.element)) {
            self.error(
                format.span, "the format '%s' has texels of '%s', not of '%s'", entry.name,
                self.types.name(entry.texel), self.types.name(info.element));
            return POISON_TYPE;
        }
        return self.types.formatted(image, entry.value);
    }
    self.error(
        format.span, "'%s' is not a storage image format; the names are those of GLSL, as 'rgba8' or 'r32ui'",
        format.value.text);
    return POISON_TYPE;
}

<* Read the set and the binding of `@Binding(set, binding)` into `numbers`. False after an error. *>
fn bool Checker.binding_numbers(&self, Tag* binding, uint[2]* numbers) {
    ConstValue set = self.list_element(binding.value, 0);
    ConstValue slot = self.list_element(binding.value, 1);
    if (set.kind != INT || slot.kind != INT || set.integer < 0 || slot.integer < 0 || set.integer > uint::max ||
        slot.integer > uint::max) {
        self.error(binding.span, "'@Binding(set, binding)' needs two integers of 0 or more");
        return false;
    }
    *numbers = { (uint)set.integer, (uint)slot.integer };
    return true;
}

<* Read a module variable with `@Uniform` or `@Storage`: a buffer binding (language, section 9.1). Its type is
   data that can be in GPU memory. A storage buffer can also hold an array without a length, written as a
   slice. With `@BufferArray`, the outer array of the type is an array of buffers: one descriptor for each
   element, or an array of descriptors without a length for a slice. The result is an index + 1 into
   `globals`, or 0 after an error. *>
fn uint Checker.read_buffer_global(&self, uint symbol, Decl decl, AttributeSet attributes, SourceSpan span) {
    Context context = self.decl_context(self.symbols[symbol].decl);
    String name = self.symbols[symbol].name;
    Tag* binding = self.find_tag(attributes, "c3sl.binding");
    Tag* buffer = self.find_tag(attributes, "c3sl.buffer");
    bool storage = buffer.value.kind == STRING && buffer.value.text == "storage";
    bool array = self.find_tag(attributes, "c3sl.array") != null;
    String attribute = storage ? "@Storage" : "@Uniform";
    if (!binding) {
        self.error(span, "the buffer '%s' needs '@Binding(set, binding)' beside '%s'", name, attribute);
        return 0;
    }
    if (self.find_tag(attributes, "c3sl.format")) {
        self.error(span, "'@Format' is for a storage image; a buffer holds the C3 layout of its type");
        return 0;
    }
    if (decl.flags.is_tlocal || decl.flags.is_extern) {
        self.error(span, "the buffer '%s' cannot be '%s'", name, decl.flags.is_tlocal ? "tlocal" : "extern");
        return 0;
    }
    if (decl.type == syntax::NO_TYPE) {
        self.error(span, "the buffer '%s' needs a type", name);
        return 0;
    }
    if (decl.value != syntax::NO_EXPR) {
        self.error(self.expr_span(context.file, decl.value), "a buffer cannot have an initializer");
        return 0;
    }
    TypeId type;
    if (array) {
        TypeRef ref = *self.tree(context.file).type(decl.type);
        if (ref.kind != ARRAY && ref.kind != SLICE) {
            self.error(
                span, "'@BufferArray' needs an array type, as in 'Frame[4]' or 'Frame[]': one buffer for each element");
            return 0;
        }
        uint length = 0;
        if (ref.kind == ARRAY) {
            length = self.length_of(context, ref.length);
            if (length == 0) return 0;
        }
        TypeId element = self.buffer_type(context, ref.inner, storage, span);
        if (element == POISON_TYPE) return 0;
        type = self.types.buffer_array(element, length);
    } else {
        type = self.buffer_type(context, decl.type, storage, span);
        if (type == POISON_TYPE) return 0;
    }
    uint[2] numbers;
    if (!self.binding_numbers(binding, &numbers)) return 0;
    self.globals.push({
        .symbol  = symbol,
        .name    = name,
        .type    = type,
        .kind    = storage ? GlobalKind.STORAGE_BUFFER : GlobalKind.UNIFORM_BUFFER,
        .dynamic = self.find_tag(attributes, "c3sl.offset") != null,
        .set     = numbers[0],
        .binding = numbers[1],
        .access  = self.access_flags(attributes),
        .span    = span,
    });
    return (uint)self.globals.len();
}

<* The type of one buffer, from the type `id` of a buffer binding: data that can be in GPU memory, or, in a
   storage buffer, an array without a length, written as a slice. POISON_TYPE after an error. *>
fn TypeId Checker.buffer_type(&self, Context context, TypeRefId id, bool storage, SourceSpan span) {
    TypeRef ref = *self.tree(context.file).type(id);
    if (ref.kind != SLICE) {
        TypeId type = self.resolve_type(context, id);
        if (type == POISON_TYPE || !self.check_gpu_type(type, span)) return POISON_TYPE;
        return type;
    }
    if (!storage) {
        self.error(span, "a uniform buffer cannot hold an array without a length; use '@Storage', or give the length");
        return POISON_TYPE;
    }
    TypeId element = self.resolve_type(context, ref.inner);
    if (element == POISON_TYPE || !self.check_gpu_type(element, span)) return POISON_TYPE;
    return self.types.array(element, 0);
}

<* True when `type` is the array without a length of a storage buffer: an array of length 0 of data, not of
   resources, and not an array of buffers. *>
fn bool TypeTable.is_runtime_array(&self, TypeId type) {
    TypeInfo* info = self.get(type);
    return info.kind == ARRAY && info.length == 0 && !info.is_buffer_array && self.kind(info.element) != RESOURCE;
}

<* Check a call of a built-in method of a resource, such as `texture.sample(sampler, uv)`. `symbol` is the
   method in the support library. A method that takes the level of detail from the derivatives, such as `sample`
   and `query_lod`, is for a fragment shader only. *>
fn TypeId Checker.check_resource_method(
    &self, Context context, ExprId id, Expr expr, uint symbol, TypeId receiver, SourceSpan span
) {
    String name = self.symbols[symbol].name;
    ResourceMethod method;
    AtomicKind atomic;
    if (image_atomic_named(name, &atomic)) {
        method = ATOMIC;
        TypeId texel = self.types.flat(self.types.get(receiver).element);
        if (texel != INT_TYPE && texel != UINT_TYPE && texel != FLOAT_TYPE) {
            self.error(span, "an atomic method needs an image of 'int', 'uint', or 'float', not '%s'",
                self.types.name(receiver));
            return POISON_TYPE;
        }
        uint format = self.types.get(receiver).format;
        if (format != NO_FORMAT && format != 3 && format != 24 && format != 33) {
            self.error(span, "an atomic method needs an image of the format 'r32f', 'r32i', or 'r32ui', or one "
                "without '@Format' (VUID-StandaloneSpirv-OpImageTexelPointer-04658)");
            return POISON_TYPE;
        }
        bool bits = atomic == AND || atomic == OR || atomic == XOR;
        if (texel == FLOAT_TYPE && (bits || atomic == COMPARE_EXCHANGE)) {
            self.error(span, "'%s' needs an image of 'int' or 'uint': SPIR-V has no such atomic operation on a "
                "'float'", name);
            return POISON_TYPE;
        }
    }
    switch (name) {
        case "sample": method = SAMPLE;
        case "sample_lod": method = SAMPLE_LOD;
        case "sample_compare": method = SAMPLE_COMPARE;
        case "sample_compare_lod": method = SAMPLE_COMPARE_LOD;
        case "fetch": method = FETCH;
        case "size": method = SIZE;
        case "load": method = LOAD;
        case "store": method = STORE;
        case "gather": method = GATHER;
        case "gather_offset": method = GATHER_OFFSET;
        case "gather_compare": method = GATHER_COMPARE;
        case "sample_grad": method = SAMPLE_GRAD;
        case "sample_bias": method = SAMPLE_BIAS;
        case "sample_offset": method = SAMPLE_OFFSET;
        case "sample_lod_offset": method = SAMPLE_LOD_OFFSET;
        case "levels": method = LEVELS;
        case "samples": method = SAMPLES;
        case "query_lod": method = QUERY_LOD;
        default:
            if (method == ATOMIC) break;
            self.error(span, "the method '%s' is not supported yet", name);
            return POISON_TYPE;
    }

    if (method.is_comparison() && self.types.flat(self.types.get(receiver).element) != FLOAT_TYPE) {
        self.error(span, "depth comparison needs a texture of 'float', not '%s'", self.types.name(receiver));
        return POISON_TYPE;
    }
    uint function = self.function_of(symbol, receiver);
    bool args_valid = self.check_args(
        context:     context,
        call:        id,
        function:    function,
        args:        self.tree(context.file).ids(expr.list),
        first_param: 1,
    );
    if (!args_valid) return POISON_TYPE;
    if (!self.check_constant_operands(context, expr, method, name)) return POISON_TYPE;
    ExprFacts* facts = self.facts(context.file, id);
    facts.operation = RESOURCE_METHOD;
    facts.function = function;
    facts.index = (uint)method.ordinal;
    if (method == ATOMIC) facts.index |= (uint)atomic.ordinal << 8;
    switch (method) {
        case SAMPLE:
        case SAMPLE_COMPARE:
        case SAMPLE_BIAS:
        case SAMPLE_OFFSET:
        case QUERY_LOD:
            self.note_fragment_use(name);
        default:
            break;
    }
    if (self.types.get(receiver).resource.is_input_attachment()) self.note_fragment_use("InputAttachment.load");
    return self.functions[function].result;
}

<* Check the arguments that SPIR-V needs as constants: the component of `gather` and `gather_offset`, which
   is 0 to 3 (VUID-StandaloneSpirv-OpImageGather-04664), and the offset of `sample_offset` and
   `sample_lod_offset`, which is a `ConstOffset` operand. An `Offset` operand that is not a constant is valid
   only on a gather without `maintenance8` (VUID-RuntimeSpirv-Offset-10213). False after an error. *>
fn bool Checker.check_constant_operands(&self, Context context, Expr expr, ResourceMethod method, String name) {
    switch (method) {
        case GATHER:
        case GATHER_OFFSET:
            ExprId component = self.method_arg(context, expr, 2);
            ConstValue* value = self.constant_of(context.file, component);
            if (!value || value.integer < 0 || value.integer > 3) {
                self.error(
                    self.expr_span(context.file, component), "the component of '%s' is a constant from 0 to 3", name);
                return false;
            }
            if (method == GATHER_OFFSET) (void)self.fold_operand(context.file, self.method_arg(context, expr, 3));
        case SAMPLE_OFFSET:
        case SAMPLE_LOD_OFFSET:
            ExprId offset = self.method_arg(context, expr, method == SAMPLE_OFFSET ? 2 : 3);
            if (!self.fold_operand(context.file, offset)) {
                self.error(
                    self.expr_span(context.file, offset), "the offset of '%s' is a constant; only 'gather_offset' "
                    "takes an offset that is not a constant", name);
                return false;
            }
        default:
            break;
    }
    return true;
}

<* True when the argument `id` is known at compile time. An initializer list of constants gets its constant
   value here, so that the lowering writes a SPIR-V constant for it. *>
fn bool Checker.fold_operand(&self, uint file, ExprId id) {
    if (self.constant_of(file, id)) return true;
    ConstValue list;
    if (self.tree(file).expr(id).kind != INIT_LIST || !self.list_constant(file, id, &list)) return false;
    self.facts(file, id).constant = self.add_constant(list);
    return true;
}

<* The argument of the method call `expr` for the parameter `param`, counted after the receiver, also when the
   call names it. *>
fn ExprId Checker.method_arg(&self, Context context, Expr expr, uint param) {
    SyntaxTree* tree = self.tree(context.file);
    foreach (position, arg : tree.ids(expr.list)) {
        Expr item = *tree.expr((ExprId)arg);
        if (item.kind != NAMED_ARG) {
            if (position == param) return (ExprId)arg;
            continue;
        }
        if (self.facts(context.file, (ExprId)arg).index == param) return item.a;
    }
    unreachable("check_args accepted a call without the argument %d", param);
}
