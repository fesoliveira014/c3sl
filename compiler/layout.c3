module c3slc;
import std::collections::list;
import c3slc::check @public, c3slc::ir @public, c3slc::syntax @public;

<* The layout validation profile of a build (language, section 5.2). *>
enum LayoutProfile {
    SCALAR,
    STD430,
}

<* Add to `uses` the types that the entry point `entry` uses in GPU memory: its push block, and each type
   that it or a function that it calls reads or writes in GPU memory. *>
fn void entry_uses(ir::Module* program, uint entry, List{GpuUse}* uses) {
    List{uint} reached;
    reached.tinit();
    collect_functions(program, entry, &reached);
    foreach (&param : program.functions.get_ref(entry).params) {
        if (param.role == PUSH) add_use(uses, { .type = param.type });
    }
    foreach (index : reached) {
        foreach (use : program.functions.get_ref(index).gpu_uses) add_use(uses, use);
    }
}

<* The groups of subgroup operations that the entry point `entry` needs, as VkSubgroupFeatureFlagBits: the
   groups of the subgroup functions that it reaches, and the basic group when it reads a subgroup input or
   calls a subgroup function or `subgroup_barrier` (language, sections 16.6 and 17.5). *>
fn uint entry_subgroup_groups(ir::Module* program, uint entry) {
    List{uint} reached;
    reached.tinit();
    collect_functions(program, entry, &reached);
    uint groups = 0;
    foreach (&io : program.functions.get_ref(entry).io) {
        switch (io.builtin) {
            case SUBGROUP_SIZE:
            case SUBGROUP_INVOCATION_ID:
            case SUBGROUP_ID:
            case NUM_SUBGROUPS:
                groups |= check::SUBGROUP_BASIC;
            default:
                break;
        }
    }
    foreach (index : reached) {
        foreach (&inst : program.functions.get_ref(index).insts) {
            if (inst.op == BARRIER && inst.a == 2) groups |= check::SUBGROUP_BASIC;
            if (inst.op != SUBGROUP) continue;
            groups |= check::SUBGROUP_BASIC | check::subgroup_group(SubgroupFunction::from_ordinal(inst.a), inst.b);
        }
    }
    return groups;
}

fn void add_use(List{GpuUse}* uses, GpuUse use) {
    foreach (&old : uses) {
        if (old.type != use.type || old.uniform != use.uniform) continue;
        old.indexed |= use.indexed;
        return;
    }
    uses.push(use);
}

fn void collect_functions(ir::Module* program, uint index, List{uint}* reached) {
    if (array::contains(reached.array_view(), index)) return;
    reached.push(index);
    foreach (&inst : program.functions.get_ref(index).insts) {
        if (inst.op == CALL) collect_functions(program, inst.a, reached);
    }
}

<* Check the std430 profile: every type that an entry point uses in GPU memory must pass the std430 rules.
   Each problem is an error at the member, or at the declaration of the type.
   @param [&inout] compilation : "A compilation after lower_modules."
   @return "Nothing; SOURCE_ERRORS when a type does not pass." *>
fn void? check_std430_profile(Compilation* compilation) {
    ir::Module* program = &compilation.program;
    List{String} reported;
    reported.tinit();
    foreach (index, &function : program.functions) {
        if (function.stage == NONE) continue;
        List{GpuUse} uses;
        uses.tinit();
        entry_uses(program, (uint)index, &uses);
        foreach (use : uses) {
            SourceSpan at = declaration_span(compilation, use.type, function);
            Std430Problem problem = program.types.std430_problem(use.type, use.indexed, at);
            if (problem.message.len == 0 || array::contains(reported.array_view(), problem.message)) continue;
            reported.push(problem.message);
            report_error(
                &compilation.diagnostics, problem.span, "%s; build with '--profile scalar', or change the layout",
                problem.message);
        }
    }
    if (compilation.diagnostics.error_count > 0) return SOURCE_ERRORS~;
}

<* The position of the name of the declaration of `type`, or of the entry point `entry` for a type without a
   declaration, such as `float[<3>]`. *>
fn SourceSpan declaration_span(Compilation* compilation, TypeId type, ir::Function* entry) {
    Checker* checker = &compilation.checker;
    TypeKind kind = checker.types.kind(type);
    bool named = kind == STRUCT || kind == TYPEDEF || kind == ENUM || kind == CONSTDEF || kind == BITSTRUCT;
    foreach (&symbol : checker.symbols) {
        bool found;
        if (named) {
            DeclRef decl = checker.types.get(type).decl;
            found = symbol.decl.file == decl.file && symbol.decl.decl == decl.decl;
        } else {
            found = symbol.name == entry.name && checker.modules[symbol.module_id].name == entry.module_name;
        }
        if (!found) continue;
        SyntaxTree* tree = checker.tree(symbol.decl.file);
        return tree.span(tree.decl(symbol.decl.decl).name);
    }
    return {};
}
