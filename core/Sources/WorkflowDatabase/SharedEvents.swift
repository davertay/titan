import DaemonEvents

public enum SharedEvents {
  /// Every type of event that the daemon appends and its clients apply.
  public static let types: [any DaemonEvent.Type] = []
}
