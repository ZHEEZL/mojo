_Static_assert(sizeof(long) == 4 && sizeof(long long) == 8 && sizeof(void *) == 8,
               "expected LLP64");

typedef struct { double d; } Single;
typedef struct { char x, y, z; } Three;
typedef struct { long long a, b; } Pair;

__declspec(noinline) Single win64_double(Single s) { return s; }

__declspec(noinline) Pair win64_indirect(Three a, Pair b) {
    b.a += a.z;
    return b;
}

int main(void) {
    Single s = {1.25};
    Three a = {1, 2, 3};
    Pair b = {39, 7};
    Pair result = win64_indirect(a, b);
    return win64_double(s).d != 1.25 || result.a != 42 || result.b != 7 || b.a != 39;
}
