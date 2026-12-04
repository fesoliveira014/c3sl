module c3sl;
import std::math;

<* The fractional part of each component: `x - floor(x)`.
   @require values::@is_floatlike(x) : "x must be a float or a float vector" *>
macro fract(x) => x - math::floor(x);

<* Each component clamped to the range 0 to 1.
   @require values::@is_floatlike(x) : "x must be a float or a float vector" *>
macro saturate(x) => math::clamp(x, ($Typeof(x))0, ($Typeof(x))1);

<* 0 for each component of `x` below `edge`, 1 for the others.
   @require values::@is_floatlike(x) : "x must be a float or a float vector" *>
macro step(edge, x) => saturate(math::floor(x - edge) + 1);

<* A smooth Hermite step from 0 at `edge0` to 1 at `edge1`.
   @require values::@is_floatlike(x) : "x must be a float or a float vector" *>
macro smoothstep(edge0, edge1, x) {
    var t = saturate((x - edge0) / (edge1 - edge0));
    return t * t * (3 - 2 * t);
}
