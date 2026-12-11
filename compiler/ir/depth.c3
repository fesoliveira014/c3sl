module c3slc::ir;
import c3slc;

<* The deepest nesting of structured control flow that spirv-val accepts: an `if`, a loop, a switch, and a `&&` or
   `||` each add a level (language, section 12). *>
const uint MAX_CONTROL_DEPTH = 1023;

<* The levels of structured control flow that an item of the kind `kind` adds around its blocks. *>
fn uint control_levels(ItemKind kind) {
    switch (kind) {
        case IF:
        case LOOP:
        case SWITCH:
            return 1;
        default:
            return 0;
    }
}

<* The deepest nesting of structured control flow in `block`. *>
fn uint control_depth(Function* f, BlockId block) {
    if (block == NO_BLOCK) return 0;
    uint deepest = 0;
    for (ItemId id = f.block(block).first; id != NO_ITEM; id = f.item(id).next) {
        Item item = *f.item(id);
        uint inner = 0;
        @each_block(f, item; BlockId nested) {
            uint depth = control_depth(f, nested);
            if (depth > inner) inner = depth;
        };
        uint depth = control_levels(item.kind) + inner;
        if (depth > deepest) deepest = depth;
    }
    return deepest;
}

<* Report each function whose control flow nests deeper than MAX_CONTROL_DEPTH levels. The inlining keeps each
   function within the limit, so the check runs after the lowering. *>
fn void check_control_depth(Module* program, DiagnosticList* diagnostics) {
    foreach (&f : program.functions) {
        uint depth = control_depth(f, f.body);
        if (depth <= MAX_CONTROL_DEPTH) continue;
        c3slc::report_error(
            diagnostics, f.name_span, "the control flow of '%s' nests %d levels deep; SPIR-V allows %d", f.name,
            depth, MAX_CONTROL_DEPTH);
    }
}
