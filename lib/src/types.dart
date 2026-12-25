enum CommandCategory {
  project('Project', 0),
  development('Development', 1),
  build('Build', 2),
  buildRunner('Build Runner', 3),
  generation('Generation', 4),
  database('Database', 5),
  queue('Queue', 6),
  schedule('Schedule', 7),
  system('System', 8);

  final String displayName;
  final int order;
  const CommandCategory(this.displayName, this.order);
}

typedef CommandFunction = Future<void> Function(List<String> args);

class CommandDefinition {
  final String command;
  final String helpInfo;
  final String description;
  final CommandCategory category;
  final int minArgs;
  final int maxArgs;
  final CommandFunction function;
  final List<String> aliases;

  /// the flags of the command, like `--connection=<name>`, each with a
  /// short text. `dox help <command>` prints them, and they do not count
  /// for [minArgs] and [maxArgs].
  final Map<String, String> options;

  const CommandDefinition({
    required this.command,
    required this.helpInfo,
    required this.description,
    required this.category,
    required this.function,
    this.minArgs = 0,
    this.maxArgs = -1, // -1 means unlimited
    this.aliases = const [],
    this.options = const {},
  });

  bool matches(String inputCommand) {
    return command == inputCommand || aliases.contains(inputCommand);
  }

  /// true when [arg] is one of [options], with or without a value
  bool isOption(String arg) {
    String name = arg.split('=').first;
    return options.keys.any((String key) => key.split('=').first == name);
  }

  bool validateArgs(List<String> args) {
    int count = args.where((String a) => !isOption(a)).length;
    if (count < minArgs) return false;
    if (maxArgs != -1 && count > maxArgs) return false;
    return true;
  }
}
