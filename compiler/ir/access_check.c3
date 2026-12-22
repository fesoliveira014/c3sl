module c3slc::ir;
import std::collections::list;
import c3sl, c3slc, c3slc::check @public;

const c3sl::AccessFlags MODE_FLAGS = { .sampled = true, .read = true, .write = true, .atomic = true };

<* The place that declares the access modes of an access: a struct member, or a binding. `name` is the text of
   the notes, as `BloomInputs.target`. *>
struct Declaration {
    c3sl::AccessFlags access;
    SourceSpan span;
    String name;
}

<* One diagnostic of the access check, so that a second entry point that makes the same access adds nothing. *>
struct AccessReport {
    SourceSpan span;
    SourceSpan declaration;
    uint mode;
}

struct AccessChecker {
    Module* program;
    DiagnosticList* diagnostics;
    List{AccessReport} reports;
}

<* Report each access of an entry point that the access attributes of its member or its binding do not allow
   (language, section 7). A member is checked only when it alone makes the index: a local variable has the
   members of all its stores, in any order, so a combined access may never take that member. With `strict`, also
   report each resource that run-time data selects, unless the binding or a member that selects it is declared
   with `@IndirectAccess`. Run it after infer_access. *>
fn void check_access(Module* program, DiagnosticList* diagnostics, bool strict) {
    @pool() {
        AccessChecker checker = { .program = program, .diagnostics = diagnostics };
        checker.reports.tinit();
        foreach (&function : program.functions) {
            if (function.stage == NONE) continue;
            foreach (use : function.accesses) {
                checker.check_use(use);
                if (strict) checker.check_resolved(function, use);
            }
        }
    };
}

fn void AccessChecker.check_use(&self, AccessUse use) {
    Declaration? member = self.member_of(use);
    if (try member && !use.combined) self.check_modes(use, member);
    if (use.kind == MEMORY) return;
    Global* global = self.program.globals.get_ref((sz)use.global);
    self.check_modes(use, { global.access, global.span, global.name });
}

<* Report each mode of `use` that `declaration` does not declare, when it declares a mode. *>
fn void AccessChecker.check_modes(&self, AccessUse use, Declaration declaration) {
    uint declared = (uint)declaration.access & (uint)MODE_FLAGS;
    if (declared == 0) return;
    uint missing = (uint)use.access & (uint)MODE_FLAGS & ~declared;
    for (uint mode = 1; mode <= missing; mode <<= 1) {
        if (!(missing & mode) || !self.first_report({ use.span, declaration.span, mode })) continue;
        c3slc::report_error(self.diagnostics, use.span, "%s", mode_error(mode, declared, use.kind == MEMORY));
        c3slc::report(
            self.diagnostics, NOTE, declaration.span, "'%s' is declared %s", declaration.name,
            attribute_text(declared));
        c3slc::report(self.diagnostics, NOTE, use.span, "this operation requires %s access", mode_name(mode));
    }
}

<* With `--strict-access`: report a resource that run-time data selects, unless its binding or a member that
   selects it in the same entry point is declared with `@IndirectAccess`. *>
fn void AccessChecker.check_resolved(&self, Function* function, AccessUse use) {
    if (use.kind != RESOURCE || use.origin == NO_ORIGIN || use.origin == CONSTANT_ORIGIN) return;
    if (self.is_member_origin(use.origin)) return;
    Global* global = self.program.globals.get_ref((sz)use.global);
    if (global.access.indirect) return;
    foreach (other : function.accesses) {
        if (other.kind != RESOURCE || other.global != use.global || other.origin == NO_ORIGIN) continue;
        if (try member = self.member_of(other) && member.access.indirect) return;
    }
    if (!self.first_report({ use.span, global.span, 0 })) return;
    c3slc::report_error(
        self.diagnostics, use.span, "run-time data that the compiler cannot follow selects the element of '%s' "
        "('--strict-access')", global.name);
    c3slc::report(
        self.diagnostics, NOTE, global.span, "declare '%s', or a member that selects its element, with "
        "'@IndirectAccess'", global.name);
}

fn bool AccessChecker.first_report(&self, AccessReport report) {
    foreach (other : self.reports) {
        if (other.mode != report.mode || other.span.source != report.span.source) continue;
        if (other.span.offset != report.span.offset || other.declaration.offset != report.declaration.offset) continue;
        if (other.declaration.source == report.declaration.source) return false;
    }
    self.reports.push(report);
    return true;
}

fn bool AccessChecker.is_member_origin(&self, uint origin) {
    OriginKind kind = self.program.access.get(origin).kind;
    return kind == PUSH || kind == BUFFER || kind == MEMORY;
}

<* The struct member that holds the index of a resource access, or the pointer of a memory access. *>
fn Declaration? AccessChecker.member_of(&self, AccessUse use) {
    if (use.origin == NO_ORIGIN || use.origin == UNKNOWN_ORIGIN) return NOT_CONSTANT~;
    uint origin = use.origin;
    if (use.kind == MEMORY) origin = self.program.access.get(origin).base;
    if (use.kind == BUFFER || !self.is_member_origin(origin)) return NOT_CONSTANT~;
    Origin value = self.program.access.get(origin);
    switch (value.kind) {
        case PUSH:
            TypeId type = self.program.functions[(sz)value.function].params[(sz)value.root].type;
            return self.declared_member(type, self.program.access.words_of(value.steps));
        case BUFFER:
            TypeId type = self.program.globals[(sz)value.root].type;
            return self.declared_member(type, self.program.access.words_of(value.steps));
        default:
            Origin address = self.program.access.get(value.base);
            TypeId pointee = pointee_type(self.program, address.base);
            List{uint} members;
            members.tinit();
            if (pointee == check::POISON_TYPE || !memory_steps(self.program, value, &members)) return NOT_CONSTANT~;
            return self.declared_member(pointee, members.array_view());
    }
}

<* The deepest struct member on the path `steps` from `type`. *>
fn Declaration? AccessChecker.declared_member(&self, TypeId type, uint[] steps) {
    TypeTable* types = self.program.types;
    Declaration? result = NOT_CONSTANT~;
    foreach (step : steps) {
        if (type == check::POISON_TYPE) break;
        TypeId flat = types.flat(type);
        TypeInfo* info = types.get(flat);
        if (info.kind == STRUCT && !info.is_gpu_ptr && step < (uint)info.members.len) {
            MemberInfo member = types.members_of(flat)[step];
            result = { member.access, member.span, string::tformat("%s.%s", info.name, member.name) };
        }
        type = step_type(types, type, step);
    }
    return result;
}

fn String mode_name(uint mode) {
    switch (mode) {
        case (uint)(c3sl::AccessFlags) { .sampled = true }: return "sampled";
        case (uint)(c3sl::AccessFlags) { .read = true }: return "storage read";
        case (uint)(c3sl::AccessFlags) { .write = true }: return "storage write";
        default: return "atomic";
    }
}

<* The error for an operation of the mode `mode` on a resource, or on GPU memory, that declares only `declared`. *>
fn String mode_error(uint mode, uint declared, bool memory) {
    uint read = (uint)(c3sl::AccessFlags) { .read = true };
    uint write = (uint)(c3sl::AccessFlags) { .write = true };
    String target = memory ? "GPU memory" : "a resource";
    if (mode == read && declared == write) {
        return memory ? "read from write-only GPU memory" : "read from a write-only resource";
    }
    if (mode == write && declared == read) {
        return memory ? "write to read-only GPU memory" : "write to a read-only resource";
    }
    switch (mode) {
        case (uint)(c3sl::AccessFlags) { .sampled = true }:
            return string::tformat("sample %s that is not declared @Sampled", target);
        case read:
            return string::tformat("read from %s that is not declared for storage reads", target);
        case write:
            return string::tformat("write to %s that is not declared for storage writes", target);
        default:
            return string::tformat("atomic operation on %s that is not declared @Atomic", target);
    }
}

<* The access attributes of the modes `declared`, as `@Sampled, @StorageReadWrite`. *>
fn String attribute_text(uint declared) {
    c3sl::AccessFlags flags = (c3sl::AccessFlags)declared;
    DString text;
    text.tinit();
    if (flags.sampled) text.append(", @Sampled");
    if (flags.read && flags.write) {
        text.append(", @StorageReadWrite");
    } else if (flags.read) {
        text.append(", @StorageRead");
    } else if (flags.write) {
        text.append(", @StorageWrite");
    }
    if (flags.atomic) text.append(", @Atomic");
    return text.str_view()[2..];
}
