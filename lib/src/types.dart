import 'dart:io';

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

  /// true: the command refuses a flag that is not in [options], and takes
  /// `--connection NAME` as `--connection=NAME`
  final bool strictOptions;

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
    this.strictOptions = false,
  });

  bool matches(String inputCommand) {
    return command == inputCommand || aliases.contains(inputCommand);
  }

  /// true when [arg] is one of [options], with or without a value
  bool isOption(String arg) {
    String name = arg.split('=').first;
    return options.keys.any((String key) => key.split('=').first == name);
  }

  /// how many of [args] count for [minArgs] and [maxArgs]
  int countArgs(List<String> args) {
    return args.where((String a) => !isOption(a)).length;
  }

  bool validateArgs(List<String> args) {
    int count = countArgs(args);
    if (count < minArgs) return false;
    if (maxArgs != -1 && count > maxArgs) return false;
    return true;
  }

  /// check [args], then run the command. [typed] is the name that the
  /// user typed. A refused command line sets exit code 1.
  Future<void> execute(String typed, List<String> args) async {
    if (strictOptions) {
      args = joinValues(args, const <String>{'--connection'});
      for (String arg in args) {
        // `dox queue:clear "$QUEUE"` with an empty variable: the queue
        // program reads an empty word as the queue `default`
        if (arg.trim().isEmpty) {
          print('An empty argument for $typed. Give a value.');
          exitCode = 1;
          return;
        }
        if (arg.startsWith('--') && !isOption(arg)) {
          print(
            'Unknown option ${arg.split('=').first} for $typed. '
            'Run `dox help $typed` to see the options.',
          );
          exitCode = 1;
          return;
        }
      }
    }
    if (!validateArgs(args)) {
      print('Invalid number of arguments for command "$typed".');
      print(
        'Expected: $minArgs${maxArgs != -1 ? ' to $maxArgs' : '+'} arguments',
      );
      print('Received: ${countArgs(args)} arguments');
      exitCode = 1;
      return;
    }
    await function(args);
  }
}

/// `--hours 48`, with a space, is sent as `--hours=48`
List<String> joinValues(List<String> args, Set<String> flags) {
  List<String> joined = <String>[];
  for (int i = 0; i < args.length; i++) {
    bool hasValue = i + 1 < args.length && !args[i + 1].startsWith('--');
    if (flags.contains(args[i]) && hasValue) {
      joined.add('${args[i]}=${args[++i]}');
    } else {
      joined.add(args[i]);
    }
  }
  return joined;
}
