module shader_test::random;
import std::math;

faultdef NOT_FOUND;

tlocal uint rng_state = 1;

struct Range {
    float low;
    float high;
}

fn void seed_random(uint seed) {
    rng_state = seed * 747796405u + 2891336453u;
}

fn uint next_random() {
    rng_state = rng_state * 747796405u + 2891336453u;
    uint word = ((rng_state >> ((rng_state >> 28u) + 4u)) ^ rng_state) * 277803737u;
    return (word >> 22u) ^ word;
}

fn float random_unit() => (float)(next_random() >> 8) * (1.0f / 16777216.0f);

fn float Range.pick(self) => self.low + (self.high - self.low) * random_unit();

fn float random_length(float[<2>] scale) {
    float[<2>] point = { random_unit(), random_unit() };
    return math::sqrt((point * scale).dot(point * scale));
}

fn int host_sum(int[] values) {
    int total;
    foreach (value : values) total += value;
    return total;
}

fn int host_first(int[] values) {
    if (try first = first_of(values)) return first;
    return 0;
}

fn int? first_of(int[] values) {
    if (values.len == 0) return NOT_FOUND~;
    return values[0];
}

