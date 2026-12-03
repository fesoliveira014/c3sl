module c3slc::check @private;
import c3slc, c3slc::syntax @public;

faultdef BAD_LITERAL;

enum ConstKind {
    NONE,
    INT,
    FLOAT,
    BOOL,
    STRING,
    LIST,
}

<* A value that the checker knows at compile time. A LIST holds its elements in `Checker.constants`. *>
struct ConstValue {
    ConstKind kind;
    int128 integer;
    double real;
    bool boolean;
    String text;
    uint list_start;
    uint list_count;
}

fn ConstValue int_value(int128 value) => { .kind = INT, .integer = value };

fn ConstValue float_value(double value) => { .kind = FLOAT, .real = value };

fn ConstValue bool_value(bool value) => { .kind = BOOL, .boolean = value };

<* True when `value` is in the range of the integer type `type`. *>
fn bool fits_integer(int128 value, TypeInfo* type) {
    uint bits = type.size * 8;
    if (type.is_signed) {
        int128 max = ((int128)1 << (bits - 1)) - 1;
        return value >= -max - 1 && value <= max;
    }
    return value >= 0 && value <= ((int128)1 << bits) - 1;
}

<* `value` reduced to the range of the integer type `type`, as the GPU computes it. *>
fn int128 wrap_integer(int128 value, TypeInfo* type) {
    uint bits = type.size * 8;
    int128 mask = ((int128)1 << bits) - 1;
    int128 low = value & mask;
    if (type.is_signed && low > (mask >> 1)) low -= mask + 1;
    return low;
}

fn int digit_value(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    char lower = c | 0x20;
    if (lower >= 'a' && lower <= 'f') return lower - 'a' + 10;
    return -1;
}

<* The value of an integer literal and its type. Without a suffix the type is the first of `int`, `uint`,
   `long`, `ulong` that holds the value; a decimal literal skips the unsigned types. This is the rule of
   `c3c` 0.8.6. *>
fn TypeId? read_integer(TypeTable* types, String text, int128* value) {
    int base = 10;
    usz index = 0;
    if (text.len > 2 && text[0] == '0') {
        switch (text[1] | 0x20) {
            case 'x':
                base = 16;
                index = 2;
            case 'b':
                base = 2;
                index = 2;
            case 'o':
                base = 8;
                index = 2;
            default:
                break;
        }
    }
    uint128 result = 0;
    uint128 limit = (uint128)ulong::max;
    for (; index < text.len; index++) {
        char c = text[index];
        if (c == '_') continue;
        int digit = digit_value(c);
        if (digit < 0 || digit >= base) break;
        result = result * (uint128)base + (uint128)digit;
        if (result > limit) return BAD_LITERAL~;
    }
    *value = (int128)result;
    String suffix = text[index..];
    TypeId[4] candidates;
    usz count;
    switch {
        case suffix == "":
            if (base == 10) {
                candidates = { INT_TYPE, LONG_TYPE, LONG_TYPE, LONG_TYPE };
            } else {
                candidates = { INT_TYPE, UINT_TYPE, LONG_TYPE, ULONG_TYPE };
            }
            count = 4;
        case suffix == "u" || suffix == "U":
            candidates[0] = UINT_TYPE;
            count = 1;
        case suffix == "l" || suffix == "L":
            candidates[0] = LONG_TYPE;
            count = 1;
        case suffix.len == 2 && (suffix[0] | 0x20) == 'u' && (suffix[1] | 0x20) == 'l':
            candidates[0] = ULONG_TYPE;
            count = 1;
        default:
            return BAD_LITERAL~;
    }
    for (usz i = 0; i < count; i++) {
        if (fits_integer(*value, types.get(candidates[i]))) return candidates[i];
    }
    return BAD_LITERAL~;
}

<* The value of a real literal and its type: `float` with the suffix `f`, `double` otherwise. *>
fn TypeId? read_real(String text, double* value) {
    TypeId type = DOUBLE_TYPE;
    bool hex = text.len > 2 && text[0] == '0' && (text[1] | 0x20) == 'x';
    if (hex) return BAD_LITERAL~;
    char last = text[^1] | 0x20;
    if (last == 'f') {
        type = FLOAT_TYPE;
        text = text[:^1];
    } else if (last == 'd') {
        text = text[:^1];
    }
    DString digits;
    digits.tinit();
    foreach (c : text) {
        if (c != '_') digits.append_char(c);
    }
    *value = digits.str_view().to_double()!;
    return type;
}

<* The value of a character literal with one character, such as `'a'` or `'\n'`. *>
fn int128? read_char(String text) {
    String inner = text[1:^2];
    if (inner.len == 1) return inner[0];
    if (inner.len < 2 || inner[0] != '\\') return BAD_LITERAL~;
    switch (inner[1]) {
        case 'n': return '\n';
        case 't': return '\t';
        case 'r': return '\r';
        case '0': return 0;
        case '\\': return '\\';
        case '\'': return '\'';
        case '"': return '"';
        case 'x':
            if (inner.len != 4) return BAD_LITERAL~;
            int high = digit_value(inner[2]);
            int low = digit_value(inner[3]);
            if (high < 0 || low < 0) return BAD_LITERAL~;
            return (int128)(high * 16 + low);
        default:
            return BAD_LITERAL~;
    }
}
