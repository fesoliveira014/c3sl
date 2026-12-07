module c3sl;

// The host side of pack_half_2x16 and unpack_half_2x16. A C3 cast to or from float16 calls a runtime function
// that c3c 0.8.6 does not link on Windows, so these functions work on the bits.

<* The bits of the 16-bit float nearest to `value`. A tie goes to the even neighbor, a value that is too large
   becomes an infinity, and a NaN stays a NaN. *>
fn ushort half_from_float(float value) @private {
    uint bits = bitcast(value, uint);
    uint sign = (bits >> 16) & 0x8000;
    uint rest = bits & 0x7fffffff;
    if (rest > 0x7f800000) return (ushort)(sign | 0x7e00);
    // 65520 and above round to infinity.
    if (rest >= 0x477ff000) return (ushort)(sign | 0x7c00);
    uint significand = (rest & 0x7fffff) | 0x800000;
    uint exponent = rest >> 23;
    uint shift = 13;
    uint half;
    if (exponent >= 113) {
        // The hidden bit adds 1 to the exponent field.
        half = ((exponent - 113) << 10) + (significand >> shift);
    } else {
        // Below 2^-25, the nearest value is zero.
        if (exponent < 102) return (ushort)sign;
        shift = 126 - exponent;
        half = significand >> shift;
    }
    uint dropped = significand & ((1u << shift) - 1);
    uint middle = 1u << (shift - 1);
    if (dropped > middle || (dropped == middle && (half & 1) != 0)) half++;
    return (ushort)(sign | half);
}

<* The value of the 16-bit float with the bits `half`. Each such value is a `float` too. *>
fn float float_from_half(ushort half) @private {
    uint sign = ((uint)half & 0x8000) << 16;
    uint exponent = ((uint)half >> 10) & 0x1f;
    uint fraction = (uint)half & 0x3ff;
    if (exponent == 0x1f) return bitcast(sign | 0x7f800000 | fraction << 13, float);
    if (exponent > 0) return bitcast(sign | (exponent + 112) << 23 | fraction << 13, float);
    float value = (float)fraction * 0x1p-24f;
    return sign != 0 ? -value : value;
}
