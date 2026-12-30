/// The first of `tries` that `make` gives, each made once. Not a lazy
/// compactMap's `first`: that runs its closure twice for the element it
/// gives (once to test it, once to return it), so a random port was bound,
/// let go and another bound, and it trapped where that one was taken.
func firstOf<T>(_ tries: Int, _ make: () -> T?) -> T? {
    for _ in 0..<tries {
        if let made = make() { return made }
    }
    return nil
}
