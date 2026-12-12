module c3sl_support_test;
import std::math;
import c3sl;

struct Root {
    GpuPtr{float} values;
    uint count;
}

fn void test_gpu_ptr_is_one_address() @test {
    assert(GpuPtr{float}::size == 8);
    assert(GpuPtr{float}::alignment == 8);
    Root root = { .values = { .address = (GpuAddress)0x1000 }, .count = 4 };
    assert(root.values.address == (GpuAddress)0x1000);
    assert(Root::size == 16);
}

fn void test_vector_and_matrix_names_are_aliases() @test {
    $assert Vec3f::typeid == float[<3>]::typeid;
    $assert Vec4u::typeid == uint[<4>]::typeid;
    $assert Mat4f::typeid == Matrix4f::typeid;
    assert(Mat4f::size == 64);
    assert(Mat3f::size == 36);
}

fn void test_fract_and_saturate_on_host() @test {
    assert(c3sl::fract(1.25f) == 0.25f);
    Vec2f fractions = c3sl::fract((Vec2f){ 1.5f, -0.25f });
    assert(fractions.x == 0.5f && fractions.y == 0.75f);
    assert(c3sl::saturate(-1.0f) == 0.0f);
    assert(c3sl::saturate(0.5f) == 0.5f);
    Vec3f clamped = c3sl::saturate((Vec3f){ -2.0f, 0.25f, 3.0f });
    assert(clamped.x == 0.0f && clamped.y == 0.25f && clamped.z == 1.0f);
}

fn void test_step_and_smoothstep_on_host() @test {
    assert(c3sl::step(0.5f, 0.2f) == 0.0f);
    assert(c3sl::step(0.5f, 0.5f) == 1.0f);
    assert(c3sl::step(0.5f, 0.7f) == 1.0f);
    Vec2f steps = c3sl::step((Vec2f){ 0.5f, 0.5f }, (Vec2f){ 0.1f, 0.9f });
    assert(steps.x == 0.0f && steps.y == 1.0f);
    assert(c3sl::smoothstep(0.0f, 1.0f, -1.0f) == 0.0f);
    assert(c3sl::smoothstep(0.0f, 1.0f, 0.5f) == 0.5f);
    assert(c3sl::smoothstep(0.0f, 1.0f, 2.0f) == 1.0f);
}

fn void test_float_tests_of_a_vector_on_host() @test {
    Vec4f v = { 1.0f, float::nan, float::inf, -float::inf };
    bool[<4>] nan = c3sl::is_nan(v);
    assert(!nan[0] && nan[1] && !nan[2] && !nan[3]);
    bool[<4>] inf = c3sl::is_inf(v);
    assert(!inf[0] && !inf[1] && inf[2] && inf[3]);
    bool[<4>] finite = c3sl::is_finite(v);
    assert(finite[0] && !finite[1] && !finite[2] && !finite[3]);
}

fn void test_half_floats_on_host() @test {
    assert(c3sl::pack_half_2x16({ 1.0f, -2.0f }) == 0xc0003c00);
    assert(c3sl::pack_half_2x16({ 65504.0f, 65519.0f }) == 0x7bff7bff);
    assert(c3sl::pack_half_2x16({ 65520.0f, -float::inf }) == 0xfc007c00);
    // Ties go to the even neighbor, also between the largest subnormal and the smallest normal value.
    assert(c3sl::pack_half_2x16({ 0x1.002p0f, 0x1.006p0f }) == 0x3c023c00);
    assert(c3sl::pack_half_2x16({ 0x1p-24f, 0x1p-25f }) == 0x00000001);
    assert(c3sl::pack_half_2x16({ 0x1.8p-25f, 0x1.ffep-15f }) == 0x04000001);
    Vec2f nan = c3sl::unpack_half_2x16(c3sl::pack_half_2x16({ float::nan, 0.0f }));
    assert(math::is_nan(nan.x) && nan.y == 0.0f);
    for (uint half = 0; half < 0x10000; half++) {
        bool is_nan = (half & 0x7c00) == 0x7c00 && (half & 0x3ff) != 0;
        if (is_nan) continue;
        uint packed = half | (half ^ 0x8000) << 16;
        Vec2f values = c3sl::unpack_half_2x16(packed);
        assert(values.x == -values.y);
        assert(c3sl::pack_half_2x16(values) == packed, "%x", half);
    }
}

fn void test_normalized_packing_on_host() @test {
    assert(c3sl::pack_unorm_4x8({ 1.0f, 0.0f, 0.2f, 7.0f }) == 0xff3300ff);
    assert(c3sl::pack_snorm_4x8({ 1.0f, -1.0f, 0.0f, -7.0f }) == 0x8100817f);
    assert(c3sl::pack_unorm_2x16({ 1.0f, -1.0f }) == 0x0000ffff);
    assert(c3sl::pack_snorm_2x16({ 1.0f, -1.0f }) == 0x80017fff);
    Vec4f lowest = c3sl::unpack_snorm_4x8(0x8000817f);
    assert(lowest == { 1.0f, -1.0f, 0.0f, -1.0f });
    assert(c3sl::unpack_snorm_2x16(0x80007fff) == { 1.0f, -1.0f });
    for (uint i = 0; i < 256; i++) {
        uint packed = i | (255 - i) << 8 | (i ^ 0x55) << 16 | i << 24;
        assert(c3sl::pack_unorm_4x8(c3sl::unpack_unorm_4x8(packed)) == packed);
        assert(c3sl::pack_unorm_2x16(c3sl::unpack_unorm_2x16(packed)) == packed);
    }
}

fn void test_inverse_sqrt_on_host() @test {
    assert(c3sl::inverse_sqrt(4.0f) == 0.5f);
    assert(c3sl::inverse_sqrt((Vec2f){ 16.0f, 0.25f }) == { 0.25f, 2.0f });
}

fn void test_mod_has_the_sign_of_the_divisor_on_host() @test {
    assert(c3sl::mod(5.5f, 2.0f) == 1.5f);
    assert(c3sl::mod(-0.5f, 2.0f) == 1.5f);
    assert(c3sl::mod(0.5f, -2.0f) == -1.5f);
    assert(c3sl::mod((Vec2f){ -1.0f, 7.0f }, 4.0f) == { 3.0f, 3.0f });
}

fn void test_outer_product_on_host() @test {
    Mat3f m = c3sl::outer_product((Vec3f){ 1.0f, 2.0f, 3.0f }, (Vec3f){ 10.0f, 20.0f, 40.0f });
    assert(m.column(1) == { 20.0f, 40.0f, 60.0f });
    assert(m.row(1) == { 20.0f, 40.0f, 80.0f });
    Mat2f n = c3sl::outer_product((Vec2f){ 1.0f, 2.0f }, (Vec2f){ 3.0f, 5.0f });
    assert(n.column(0) == { 3.0f, 6.0f } && n.column(1) == { 5.0f, 10.0f });
    Mat4f w = c3sl::outer_product((Vec4f){ 1.0f, 2.0f, 3.0f, 4.0f }, (Vec4f){ 0.0f, 0.0f, 0.0f, 2.0f });
    assert(w.column(3) == { 2.0f, 4.0f, 6.0f, 8.0f } && w.column(0) == {});
}

fn void test_push_is_aligned_checks_each_pushed_pointer() @test {
    EntryReflection reflection = {
        .push_size     = 20,
        .push_pointers = { { .offset = 0, .alignment = 16 }, { .offset = 8, .alignment = 4 } },
    };
    ulong[3] push = { 0x1000, 0x2004, 0 };
    char[] bytes = ((char*)&push)[:20];
    assert(reflection.push_is_aligned(bytes));
    push[0] = 0x1008;
    assert(!reflection.push_is_aligned(bytes));
    push[0] = 0;
    push[1] = 0x2002;
    assert(!reflection.push_is_aligned(bytes));
    push[1] = 0;
    assert(reflection.push_is_aligned(bytes));
}

fn void test_resource_usage_reads_and_writes() @test {
    c3sl::ResourceUsage usage = { .access = { .sampled = true } };
    assert(usage.reads() && !usage.writes());
    usage.access = { .read = true };
    assert(usage.reads() && !usage.writes());
    usage.access = { .write = true };
    assert(!usage.reads() && usage.writes());
    usage.access = { .atomic = true };
    assert(usage.reads() && usage.writes(), "an atomic operation reads and writes");
    usage.access = { .query = true };
    assert(!usage.reads() && !usage.writes(), "a query of the size reads no contents");
}

fn void test_resource_usage_resolution_and_tracking() @test {
    c3sl::AccessResolution[3] resolutions = { EXACT, CONSERVATIVE, UNRESOLVED };
    c3sl::UsageOrigin[2] origins = { DESCRIPTOR, PUSH_CONSTANT };
    String[2] paths = { "texture_index", "" };
    uint[3] counts = { 1, 4, 0 };
    foreach (resolution : resolutions) {
        foreach (origin : origins) {
            foreach (path : paths) {
                foreach (count : counts) {
                    for (char bits = 0; bits < 8; bits++) {
                        c3sl::ResourceUsage usage = {
                            .origin      = origin,
                            .member_path = path,
                            .resolution  = resolution,
                            .reach       = (c3sl::AccessReach)bits,
                            .array_count = count,
                        };
                        bool spread = usage.reach.bounded || usage.reach.indirect;
                        bool whole_array = origin == DESCRIPTOR && path.len == 0 && count != 1;
                        bool expected = resolution == UNRESOLVED || spread || whole_array;
                        assert(usage.is_resolved() == (resolution != UNRESOLVED));
                        assert(usage.requires_conservative_tracking() == expected,
                            "%s %s '%s' count %d reach %d", resolution, origin, path, count, bits);
                        assert(usage.is_resolved() || usage.requires_conservative_tracking());
                    }
                }
            }
        }
    }
}
