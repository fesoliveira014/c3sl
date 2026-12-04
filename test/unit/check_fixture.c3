module c3slc_test;
import c3slc, c3slc::check @public, c3slc::syntax @public;

const String CHECK_PREFIX = "module case_shader;\nimport std::atomic, c3sl, shader_test::doubler;\n";

<* Find the imports of one shader file `text`, then parse and check it with the support library and the
   test shaders. Destroy the result with c3slc::destroy_compilation. *>
fn Compilation check_text(String text) {
    Compilation compilation = c3slc::create_compilation(mem);
    compilation.files.push(c3slc::add_source(&compilation.sources, "case.c3sl", text));
    String[2] dirs = { "lib/c3sl.c3l", "test/shaders" };
    if (catch c3slc::find_imports(&compilation, dirs[..])) return compilation;
    if (catch c3slc::parse_modules(&compilation)) return compilation;
    (void)c3slc::check_modules(&compilation);
    return compilation;
}

fn void assert_no_check_errors(Compilation* compilation) {
    if (compilation.diagnostics.error_count == 0) return;
    Diagnostic diagnostic = compilation.diagnostics.items[0];
    SourcePosition position = c3slc::position_of(&compilation.sources, diagnostic.span.source, diagnostic.span.offset);
    unreachable("%d errors; the first is at %d:%d: %s",
        compilation.diagnostics.error_count, position.line, position.column, diagnostic.message);
}

<* Check that `CHECK_PREFIX` + `text` has exactly one error, that its message contains `message_part`, and
   that it is at the first occurrence of `located` in `text`. A text that the checker accepts is lowered too,
   as `c3slc --check` does. *>
fn void expect_check_error(String text, String message_part, String located) {
    String full = string::tformat("%s%s", CHECK_PREFIX, text);
    Compilation compilation = check_text(full);
    defer c3slc::destroy_compilation(&compilation);
    if (compilation.diagnostics.error_count == 0 && compilation.has_checker) {
        // check_text returns the compilation by value, so the checker points at the old copy.
        compilation.checker.diagnostics = &compilation.diagnostics;
        compilation.checker.sources = &compilation.sources;
        (void)c3slc::lower_modules(&compilation);
    }
    usz count = compilation.diagnostics.error_count;
    if (count != 1) {
        String first = count > 0 ? compilation.diagnostics.items[0].message : "";
        unreachable("'%s' has %d errors, not 1; the first is: %s", text, count, first);
    }
    Diagnostic diagnostic = compilation.diagnostics.items[0];
    assert(
        diagnostic.message.contains(message_part), "the message '%s' does not contain '%s'", diagnostic.message,
        message_part);
    sz? at = full.index_of(located);
    if (catch at) unreachable("'%s' is not in the text", located);
    assert(diagnostic.span.source == (SourceId)0 && diagnostic.span.offset == at,
        "the error '%s' is not at '%s'", diagnostic.message, located);
}

<* The type that the declaration `name` of module `module_name` declares. *>
fn TypeId type_named(Compilation* compilation, String module_name, String name) {
    Checker* checker = &compilation.checker;
    foreach (index, &symbol : checker.symbols) {
        if (symbol.name == name && checker.modules[symbol.module_id].name == module_name) return symbol.type;
    }
    unreachable("no type '%s' in '%s'", name, module_name);
}

fn ConstValue constant_named(Compilation* compilation, String name) {
    Checker* checker = &compilation.checker;
    foreach (&symbol : checker.symbols) {
        if (symbol.name == name) {
            assert(symbol.constant > 0, "'%s' has no value", name);
            return checker.constants[(sz)symbol.constant - 1];
        }
    }
    unreachable("no constant '%s'", name);
}

fn void expect_layout(Compilation* compilation, String name, uint size, uint alignment, uint[] offsets) {
    TypeTable* types = &compilation.checker.types;
    TypeId type = type_named(compilation, "case_shader", name);
    TypeInfo* info = types.get(type);
    assert(info.size == size && info.alignment == alignment,
        "'%s' has size %d and alignment %d, not %d and %d", name, info.size, info.alignment, size, alignment);
    MemberInfo[] members = types.members_of(type);
    assert(members.len == offsets.len, "'%s' has %d members, not %d", name, members.len, offsets.len);
    foreach (index, offset : offsets) {
        assert(members[index].offset == offset,
            "'%s.%s' is at %d, not %d", name, members[index].name, members[index].offset, offset);
    }
}
