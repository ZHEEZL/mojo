"""C ABI for timing stdlib methods without allocation or text conversion."""


@export
def count_lines(p: ImmPointer[UInt8, ImmUntrackedOrigin], n: Int) abi(.c) -> Int:
    var text = StringSpan(unsafe_from_utf8=Span(unsafe_ptr=p, length=n))
    return text.count("\n")


@export
def all_digits(p: ImmPointer[UInt8, ImmUntrackedOrigin], n: Int) abi(.c) -> Int:
    var text = StringSpan(unsafe_from_utf8=Span(unsafe_ptr=p, length=n))
    return Int(text.is_ascii_digit())
