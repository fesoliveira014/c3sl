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
