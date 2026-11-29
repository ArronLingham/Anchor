@main
enum PointerButtonPressesTests {
    static func main() {
        var presses = PointerButtonPresses()
        precondition(presses.isEmpty)

        presses.capture(3)
        precondition(presses.contains(3))
        precondition(!presses.isEmpty)
        precondition(!presses.release(4), "An unrelated release must pass through")
        precondition(presses.release(3), "A swallowed down must own its release")
        precondition(presses.isEmpty)

        presses.capture(3)
        presses.capture(4)
        presses.capture(3)
        presses.discardReleased { $0 == 4 }
        precondition(!presses.contains(3), "A lost physical release must stop draining")
        precondition(presses.contains(4), "An independently held button must keep draining")
        precondition(presses.release(4))
        precondition(presses.isEmpty)

        print("Pointer side-button matched-release lifecycle checks passed")
    }
}
