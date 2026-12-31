/// Debug output of the app, the only place that calls `print`. Release builds print nothing
/// and do not even build the text.
enum Logger {
    static func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        print(message())
        #endif
    }
}
