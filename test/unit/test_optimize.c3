module c3slc_test;
import std::io, std::collections::list;
import c3slc, c3slc::check @public, c3slc::ir @public, c3slc::spirv @public;

<* Check `text` after CHECK_PREFIX, lower and optimize it, and return the IR as text. The SPIR-V writer also runs
   on each entry point, so an IR that the writer cannot take fails the test. *>
fn String optimized_text(String text) {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, text));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    c3slc::lower_modules(&compilation)!!;
    c3slc::optimize_modules(&compilation);
    foreach (index, &function : compilation.program.functions) {
        if (function.stage != NONE) checked_layout(spirv::write_entry_point(&compilation.program, (uint)index));
    }
    DString dump;
    dump.tinit();
    ir::write_module(&compilation.program, &dump)!!;
    return dump.str_view();
}

<* The IR of the function `name` in `dump`. *>
fn String function_text(String dump, String name) {
    sz start = dump.index_of(string::tformat("::%s:", name))!!;
    String rest = dump[start..];
    sz end = rest.index_of("\n}")!!;
    return rest[:end];
}

<* Like optimized_text, and return the SPIR-V of the entry point `entry`, in the temporary allocator. *>
fn uint[] optimized_spirv(String text, String entry = "compute") {
    Compilation compilation = check_text(string::tformat("%s%s", CHECK_PREFIX, text));
    defer c3slc::destroy_compilation(&compilation);
    assert_no_check_errors(&compilation);
    c3slc::lower_modules(&compilation)!!;
    c3slc::optimize_modules(&compilation);
    foreach (index, &function : compilation.program.functions) {
        if (function.name == entry) return checked_layout(spirv::write_entry_point(&compilation.program, (uint)index));
    }
    unreachable("no entry point");
}

fn void test_optimizer_promotes_slots_with_one_store() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    if (id.x < root.count) root.output[id.x] = root.input[id.x] * 2.0f;
}`), "compute");
        assert(!dump.contains("slot "), "%s", dump);
        assert(!dump.contains("= LOAD ") && !dump.contains("STORE slot"), "%s", dump);
    };
}

fn void test_optimizer_merges_slots_that_an_if_stores() @test {
    @pool() {
        const String TEXT = `
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    float x = 1.0f;
    if (id.x > 2) x = 2.0f;
    push.root.load().output[id.x] = x;
}`;
        String dump = function_text(optimized_text(TEXT), "compute");
        assert(!dump.contains("slot "), "%s", dump);
        assert(dump.contains("MERGE float (%"), "%s", dump);
        assert(count_instructions(optimized_spirv(TEXT), spirv::OP_PHI) == 1);
    };
}

fn void test_optimizer_merges_loop_counters() @test {
    @pool() {
        const String TEXT = `
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    float sum = 0.0f;
    for (uint i = 0; i < id.y; i++) {
        if (i == 7) break;
        if (i == 3) continue;
        sum += (float)i;
    }
    push.root.load().output[id.x] = sum;
}`;
        String dump = function_text(optimized_text(TEXT), "compute");
        assert(!dump.contains("slot "), "%s", dump);
        assert(dump.contains("MERGE uint"), "%s", dump);
        assert(dump.contains("MERGE float"), "%s", dump);
        assert(count_instructions(optimized_spirv(TEXT), spirv::OP_PHI) >= 2);
    };
}

fn void test_optimizer_orders_merge_values_by_edge() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint v = 1;
    for (uint i = 0; i < id.y; i++) {
        if (i == 3) {
            v = 10;
            continue;
        }
        if (i == 7) {
            v = 20;
            break;
        }
        v = 30;
    }
    push.root.load().output[id.x] = (float)v;
}`), "compute");
        assert(dump.contains("%5 = MERGE uint (%3, %16)"), "the loop header: entry, then back edge: %s", dump);
        assert(dump.contains("%11 = CONSTANT uint 10"), "%s", dump);
        assert(dump.contains("%14 = CONSTANT uint 20"), "%s", dump);
        assert(dump.contains("%15 = CONSTANT uint 30"), "%s", dump);
        assert(dump.contains("%16 = MERGE uint (%11, %15)"), "the continue block: continue, then body end: %s", dump);
        assert(dump.contains("%18 = MERGE uint (%5, %14, -)"), "the exit: condition, break, no back edge: %s", dump);
    };
}

fn void test_optimizer_merges_slots_after_a_return() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint n = id.x;
    if (n > 4) {
        n = 9;
        if (id.y == 0) return;
    } else {
        do {
            n += 2;
            if (n > 100) break;
        } while (n < id.y);
    }
    push.root.load().output[id.x] = (float)n;
}`), "compute");
        assert(!dump.contains("slot "), "%s", dump);
        assert(dump.contains("MERGE uint"), "%s", dump);
    };
}

fn void test_optimizer_merges_slots_that_a_switch_stores() @test {
    @pool() {
        String text = `
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint n = 1;
    switch (id.x) {
        case 0:
            n = 5;
        case 1:
            if (id.y > 2) {
                n = 7;
                break;
            }
            n = 8;
        default:
            break;
    }
    uint m = 4;
    switch (id.y) {
        case 3: m = 2;
    }
    push.root.load().output[id.x] = (float)(n + m);
}`;
        String dump = function_text(optimized_text(text), "compute");
        assert(!dump.contains("slot "), "%s", dump);
        assert(dump.count("MERGE uint (") == 2, "%s", dump);
        assert(dump.contains("MERGE uint (-, "), "a switch with a default body has no edge from the switch: %s", dump);
        assert(count_instructions(optimized_spirv(text), spirv::OP_PHI) == 2);
    };
}

fn void test_optimizer_keeps_slots_that_a_switch_with_nextcase_stores() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint n = 1;
    switch (id.x) {
        case 0:
            n = 5;
            nextcase;
        case 1:
            n += 2;
        default:
            break;
    }
    push.root.load().output[id.x] = (float)n;
}`), "compute");
        assert(dump.contains("slot 0 n: uint"), "%s", dump);
        assert(!dump.contains("MERGE"), "%s", dump);
    };
}

fn void test_optimizer_keeps_slots_with_a_path_store() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    float[<2>] v = { 1.0f, 2.0f };
    v.x = (float)id.x;
    push.root.load().output[id.x] = v.x + v.y;
}`), "compute");
        assert(dump.contains("STORE slot 0, %7 path"), "%s", dump);

        String scratch = `
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    float[8] values @noinit;
    uint slot = id.x & 7u;
    values[slot] = push.root.load().input[id.x];
    push.root.load().output[id.x] = values[slot];
}`;
        uint[] uninitialized = optimized_spirv(scratch);
        uint[] zeroed = optimized_spirv(scratch.treplace(" @noinit", ""));
        assert(count_instructions(uninitialized, spirv::OP_STORE) == 2, "only the element and the output");
        assert(count_instructions(zeroed, spirv::OP_STORE) == 3, "the default also clears the array");
    };
}

fn void test_optimizer_loads_only_the_members_that_the_code_reads() @test {
    @pool() {
        const String TEXT = `
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    push.root.load().output[id.x] = 1.0f;
    push.root.load().output[id.y] = (float)root.count;
}`;
        String dump = function_text(optimized_text(TEXT), "compute");
        assert(!dump.contains("GPU_LOAD DoublerRoot"), "%s", dump);
        sz narrow = dump.index_of("GPU_LOAD uint")!!;
        sz store = dump.index_of("GPU_STORE")!!;
        assert(narrow < store, "the load of 'count' must stay at the place of 'root.load()': %s", dump);
        assert(dump.contains("in DoublerRoot path ("), "%s", dump);
        assert(count_instructions(optimized_spirv(TEXT), spirv::OP_ACCESS_CHAIN) >= 1);
    };
}

fn void test_optimizer_loads_each_member_when_the_code_reads_them_all() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    if (id.x < root.count) root.output[id.x] = root.input[id.x] * 2.0f;
}`), "compute");
        assert(!dump.contains("GPU_LOAD DoublerRoot"), "%s", dump);
        assert(dump.count("in DoublerRoot path (") == 3, "%s", dump);
        String nested = function_text(optimized_text(`
struct Range { float near; float far; }
struct View { Range depth; Range width; }
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    GpuPtr{View} views = { push.root.load().input.address };
    View view = views[id.x];
    push.root.load().output[id.x] = view.depth.near + view.width.far;
}`), "compute");
        assert(nested.count("in View path (") == 2, "each member of 'view' has a part that nothing reads: %s", nested);
    };
}

fn void test_optimizer_removes_repeated_instructions() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint a = id.x + id.y;
    uint b = id.y + id.x;
    push.root.load().output[id.x] = (float)(a * b);
}`), "compute");
        assert(dump.count("ADD uint") == 1, "%s", dump);
        assert(dump.count("EXTRACT uint %2, 0") == 1, "%s", dump);
    };
}

fn void test_optimizer_does_not_reuse_a_value_from_inside_an_if() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint a = 0;
    if (id.y > 2) a = id.x * id.y;
    uint b = id.x * id.y;
    push.root.load().output[id.x] = (float)(a + b);
}`), "compute");
        assert(dump.count("MUL uint") == 2, "%s", dump);
    };
}

fn void test_optimizer_writes_the_parts_of_values_that_the_code_takes_apart() @test {
    @pool() {
        uint[] words = optimized_spirv(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    if (id.x >= root.count) return;
    root.output[id.x] = root.input[id.x] * 2.0f;
}`);
        assert(count_instructions(words, spirv::OP_COMPOSITE_CONSTRUCT) == 0, "the push struct is not built");
        assert(count_instructions(words, spirv::OP_COMPOSITE_EXTRACT) <= 4, "the members come from the loaded record");
    };
}

fn void test_optimizer_copies_a_record_that_the_code_uses_whole() @test {
    @pool() {
        uint[] words = optimized_spirv(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    root.count += id.x;
    push.root.store(root);
}`);
        // The record without the layout for the change; the store then writes its three members, not the whole record.
        // The other two stores are those of the local variable.
        assert(count_instructions(words, spirv::OP_COMPOSITE_CONSTRUCT) >= 1 && !count_instructions(words, spirv::OP_COPY_LOGICAL));
        assert(count_instructions(words, spirv::OP_STORE) == 5);
        // An index that is not a constant keeps the record in a local variable. The loads of its parts, 7 besides the
        // two of the root record, still see the memory before the first of the two stores.
        words = optimized_spirv(`
struct Range { float near; float far; }
struct Table { uint count; Range range; float[4] values; }
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    DoublerRoot root = push.root.load();
    GpuPtr{Table} tables = { root.output.address };
    Table table = tables.load();
    tables[0].values[id.x & 3] = 1.0f;
    root.input[id.x] = table.values[id.x & 3] + table.range.far;
}`);
        uint loads, stores;
        for (usz i = 5; i < words.len; i += (usz)(words[i] >> 16)) {
            ushort op = (ushort)(words[i] & 0xffff);
            uint operands = words[i] >> 16;
            // Only a GPU address needs the operand `Aligned`.
            if (op == spirv::OP_LOAD && operands > 4) {
                assert(!stores, "a load of the record comes after the store");
                loads++;
            }
            if (op == spirv::OP_STORE && operands > 3) stores++;
        }
        assert(loads == 9 && stores == 2, "%d loads, %d stores", loads, stores);
    };
}

fn void test_optimizer_inlines_calls() @test {
    @pool() {
        const String TEXT = `
fn float twice(float x) @NoContraction => x * 2.0f;
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    float total = twice((float)id.x);
    for (uint i = 0; i < id.y; i++) total += twice(total);
    push.root.load().output[id.x] = total;
}`;
        String dump = function_text(optimized_text(TEXT), "compute");
        assert(!dump.contains("CALL"), "%s", dump);
        uint[] words = optimized_spirv(TEXT);
        assert(count_instructions(words, spirv::OP_FUNCTION_CALL) == 0);
        uint exact;
        for (usz i = 5; i < words.len; i += (usz)(words[i] >> 16)) {
            if ((ushort)(words[i] & 0xffff) == spirv::OP_DECORATE && words[i + 2] == spirv::DECORATION_NO_CONTRACTION) exact++;
        }
        // Both multiplies keep their rounding rule. The caller's addition is ordinary.
        assert(exact == 2);
    };
}

fn void test_optimizer_inlines_calls_with_an_early_return() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void bump(uint* value, uint by) {
    if (by == 0) return;
    *value += by;
}
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint count = 1;
    bump(&count, id.x);
    push.root.load().output[id.x] = (float)count;
}`), "compute");
        assert(!dump.contains("CALL"), "%s", dump);
        assert(!dump.contains("loop"), "%s", dump);
        assert(!dump.contains("slot 0"), "%s", dump);
        assert(dump.contains("= MERGE uint ("), "%s", dump);
    };
}

fn void test_optimizer_inlines_returns_in_a_switch() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn float scale(uint mode, float value) {
    switch (mode) {
        case 0: return value + 1.0f;
        case 1: return value * 2.0f;
    }
    return 0.0f;
}
fn uint pick(uint value) {
    if (value > 4) {
        switch (value) {
            case 5: return 1;
        }
        return 2;
    }
    return 3;
}
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    push.root.load().output[id.x] = scale(id.y, 3.0f) + (float)pick(id.x);
}`), "compute");
        assert(!dump.contains("CALL"), "%s", dump);
        assert(dump.count("loop {") == 2, "a return before the end of the function needs a loop: %s", dump);
        assert(dump.contains("continue"), "%s", dump);
    };
}

fn void test_optimizer_inlines_a_return_in_an_else_block() @test {
    @pool() {
        String text = `
fn uint late(uint x) {
    if (x > 4) {
        x += 1;
    } else {
        return 77;
    }
    return x * 77;
}
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    push.root.load().output[id.x] = (float)late(id.x);
}`;
        String dump = function_text(optimized_text(text), "compute");
        assert(!dump.contains("CALL"), "%s", dump);
        assert(!dump.contains("loop"), "%s", dump);
        assert(!dump.contains("%0"), "each operand has a definition before it: %s", dump);
        assert(count_instructions(optimized_spirv(text), spirv::OP_PHI) == 1);
    };
}

fn void test_optimizer_keeps_calls_with_a_return_in_a_loop() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn uint find(uint value) {
    for (uint i = 0; i < 4; i++) {
        if (i == value) return i;
    }
    return 9;
}
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    push.root.load().output[id.x] = (float)find(id.x);
}`), "compute");
        assert(dump.contains("CALL uint find ("), "%s", dump);
    };
}

const String BIG_ENTRY =
    "fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {\n";

<* A function `big` with more instructions than SHARED_INLINE_LIMIT, and an entry point that calls it `calls`
   times. *>
fn String big_callee_text(uint calls) {
    DString text;
    text.tinit();
    text.append("fn uint big(uint x) {\n    uint a = x;\n");
    for (uint i = 0; i < 100; i++) text.appendf("    a = a * %d + x;\n", i + 3);
    text.append("    return a;\n}\n");
    text.append(BIG_ENTRY);
    text.append("    uint total = 0;\n");
    for (uint i = 0; i < calls; i++) text.appendf("    total += big(id.x + %d);\n", i);
    text.append("    push.root.load().output[id.x] = (float)total;\n}\n");
    return text.str_view();
}

fn void test_optimizer_inlines_a_big_function_with_one_call_site() @test {
    @pool() {
        String dump = function_text(optimized_text(big_callee_text(1)), "compute");
        assert(!dump.contains("CALL"), "%s", dump);
    };
}

fn void test_optimizer_keeps_calls_of_a_big_function_with_many_call_sites() @test {
    @pool() {
        String dump = function_text(optimized_text(big_callee_text(2)), "compute");
        assert(dump.contains("CALL uint big ("), "%s", dump);
    };
}

fn void test_optimizer_does_not_grow_a_chain_of_calls_exponentially() @test {
    @pool() {
        DString text;
        text.tinit();
        text.append("fn uint c0(uint x) { if (x > 9) return 1; return x; }\n");
        for (uint i = 1; i < 40; i++) {
            text.appendf(
                "fn uint c%d(uint x) { if (x > %d) return c%d(x + 1); return c%d(x); }\n",
                i,
                i % 7,
                i - 1,
                i - 1,
            );
        }
        text.append(BIG_ENTRY);
        text.append("    push.root.load().output[id.x] = (float)c39(id.x);\n}\n");
        uint[] words = optimized_spirv(text.str_view());
        assert(words.len < 40 * 2 * ir::SHARED_INLINE_LIMIT * 8, "%d words", words.len);
    };
}

fn void test_optimizer_folds_integer_constants() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint a = 3;
    uint b = a * 4 + 1;
    uint c = 0xFFFFFFFF;
    uint d = c + 2;
    push.root.load().output[b + d] = 1.0f;
}`), "compute");
        assert(dump.contains("CONSTANT ulong 56"), "the index b + d is not 14:\n%s", dump);
        assert(!dump.contains("= MUL uint") && !dump.contains("= ADD uint"), "%s", dump);
    };
}

fn void test_optimizer_keeps_undefined_integer_operations() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint a = 7;
    uint zero = 0;
    uint wide = 40;
    push.root.load().output[id.x] = (float)(a / zero + a % zero + (a << wide));
}`), "compute");
        assert(dump.contains("= DIV uint"), "%s", dump);
        assert(dump.contains("= REM uint"), "%s", dump);
        assert(dump.contains("= SHL uint"), "%s", dump);
    };
}

fn void test_optimizer_keeps_constant_indexes_out_of_range_dynamic() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn float pick(float[<4>] v, uint i) => v[i];
fn float at(float[4] a, uint i) => a[i];
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    float[<4>] v = { 1.0f, 2.0f, 3.0f, (float)id.x };
    float[4] a = { 1.0f, 2.0f, 3.0f, (float)id.y };
    push.root.load().output[id.x] = pick(v, 7) + at(a, 9);
}`), "compute");
        assert(dump.contains("EXTRACT_DYNAMIC float"), "%s", dump);
        assert(dump.contains("LOAD float slot"), "%s", dump);
    };
}

fn void test_optimizer_inlines_calls_with_a_pointer_parameter() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void bump(uint* value, uint by) {
    *value += by;
}
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    uint count = 1;
    bump(&count, id.x);
    push.root.load().output[id.x] = (float)count;
}`), "compute");
        assert(!dump.contains("CALL"), "%s", dump);
        assert(!dump.contains("slot "), "%s", dump);
        assert(dump.contains("ADD uint %3, %4"), "the store of 'bump' does not reach 'count':\n%s", dump);
    };
}

fn void test_optimizer_folds_composites() @test {
    @pool() {
        String dump = function_text(optimized_text(`
fn void compute(DoublerPush push @Push, uint[<3>] id @GlobalInvocationId) @Compute @LocalSize(64, 1, 1) {
    float[<4>] v = { 1.0f, 2.0f, 3.0f, (float)id.x };
    float[<2>] w = v.yw;
    push.root.load().output[id.x] = v.z + w.y;
}`), "compute");
        assert(!dump.contains("EXTRACT float"), "%s", dump);
        assert(!dump.contains("SHUFFLE"), "%s", dump);
        assert(dump.contains("CONSTANT float 3.0"), "%s", dump);
    };
}
