const std = @import("std");
const lnoise = @import("linenoise");

const CommandList = @import("executable.zig").CommandList;

const CompletionArgs = struct {
    completable_files_list: std.ArrayList([]const u8),
    input: []const u8,
    cmd_prefix: []const u8,
};

pub const Completions = struct {
    io: std.Io,
    cmd_list: CommandList,
    arena: std.heap.ArenaAllocator,
    // callback_arena gets reset on every callback
    callback_arena: std.heap.ArenaAllocator,
    env_map: *std.process.Environ.Map,
    registered: std.StringHashMap([]const u8) = undefined,

    pub fn init(
        io: std.Io,
        allocator: std.mem.Allocator,
        env_map: *std.process.Environ.Map,
    ) !Completions {
        const cmd_list = try CommandList.init(
            io,
            allocator,
            env_map.get("PATH") orelse "",
        );

        const arena = std.heap.ArenaAllocator.init(allocator);
        const cb_arena = std.heap.ArenaAllocator.init(allocator);

        return .{
            .io = io,
            .cmd_list = cmd_list,
            .arena = arena,
            .callback_arena = cb_arena,
            .env_map = env_map,
        };
    }

    pub fn deinit(self: *Completions) void {
        self.cmd_list.deinit();
        self.registered.deinit();
        self.arena.deinit();
        self.callback_arena.deinit();
    }

    // Can't register the callback in the struct init, because the value used inside there is a local
    // variable. There's only a pointer to the actual object available after it is returned
    pub fn register(self: *Completions) !void {
        const arena_allocator = self.arena.allocator();
        self.registered = .init(arena_allocator);
        // lnoise.linenoiseSetMultiLine(1);
        lnoise.linenoiseSetCompletionCallback(callback, self);
        _ = lnoise.linenoiseHistorySetMaxLen(420);
        if (self.env_map.get("HISTFILE")) |histfile| {
            try self.loadHistory(histfile);
        }
    }

    pub fn prompt(self: *Completions) [*c]u8 {
        _ = self;
        return lnoise.linenoise("$ ");
    }

    pub fn addHistory(self: *Completions, line: [*c]u8) void {
        _ = self;
        _ = lnoise.linenoiseHistoryAdd(line);
    }

    pub fn loadHistory(self: *Completions, path: []const u8) !void {
        const arena_allocator = self.arena.allocator();
        const pathz = try arena_allocator.dupeSentinel(u8, path, 0);
        defer arena_allocator.free(pathz);

        const resp = lnoise.linenoiseHistoryLoad(pathz.ptr);
        if (resp != 0) return error.LoadHistoryError;
    }

    pub fn saveHistory(self: *Completions, path: []const u8) !void {
        const arena_allocator = self.arena.allocator();
        const pathz = try arena_allocator.dupeSentinel(u8, path, 0);
        defer arena_allocator.free(pathz);

        const resp = lnoise.linenoiseHistorySave(pathz.ptr);
        if (resp != 0) return error.LoadHistoryError;
    }

    pub fn appendHistory(self: *Completions, path: []const u8) !void {
        const arena_allocator = self.arena.allocator();
        const pathz = try arena_allocator.dupeSentinel(u8, path, 0);
        defer arena_allocator.free(pathz);

        const resp = lnoise.linenoiseHistoryAppend(pathz.ptr);
        if (resp != 0) return error.LoadHistoryError;
    }

    pub fn getHistory(self: *Completions, allocator: std.mem.Allocator) ![][]u8 {
        _ = self;
        var history_list = std.ArrayList([]u8).empty;
        var c_history: [*c][*c]u8 = undefined;
        const len = lnoise.getHistory(&c_history);
        const history = c_history[0..@intCast(len)];

        for (history) |entry| {
            // entry should be 0-terminated
            const line: []u8 = std.mem.span(entry);
            try history_list.append(allocator, line);
        }

        return try history_list.toOwnedSlice(allocator);
    }

    fn handleCompletableArguments(
        self: *Completions,
        raw_input: []const u8,
        last_space_idx: usize,
    ) !CompletionArgs {
        var completable_files_list: std.ArrayList([]const u8) = undefined;
        var input = raw_input[last_space_idx + 1 ..];
        var cmd_prefix = raw_input[0 .. last_space_idx + 1];

        // see if command has registered completer scripts
        const first_space_idx = std.mem.findScalar(u8, raw_input, ' ') orelse 0;
        const command = raw_input[0..first_space_idx];

        if (self.registered.get(command)) |path| {
            const arena_allocator = self.arena.allocator();
            var argv = std.ArrayList([]const u8).empty;
            try argv.append(arena_allocator, path);
            try argv.append(arena_allocator, command);

            var rest_iter = std.mem.splitBackwardsScalar(u8, raw_input, ' ');
            var idx: usize = 0;
            while (idx < 2) : (idx += 1) {
                const arg = if (rest_iter.next()) |a| a else "";
                try argv.append(arena_allocator, arg);
            }

            completable_files_list = std.ArrayList([]const u8).empty;

            var env: std.process.Environ.Map = .init(arena_allocator);
            defer env.deinit();
            const raw_input_len = try arena_allocator.print("{d}", .{raw_input.len});
            try env.put("COMP_LINE", raw_input);
            try env.put("COMP_POINT", raw_input_len);

            const result = try std.process.run(arena_allocator, self.io, .{
                .argv = argv.items,
                .environ_map = &env,
            });
            defer arena_allocator.free(result.stdout);
            defer arena_allocator.free(result.stderr);

            // std.debug.print("\r\n*{s}*\r\n", .{result.stdout});
            var cmd_iter = std.mem.tokenizeScalar(u8, result.stdout, '\n');

            while (cmd_iter.next()) |cmd_nxt| {
                const cmd_completion = try arena_allocator.dupe(u8, cmd_nxt);
                try completable_files_list.append(arena_allocator, cmd_completion);
            }

            if (completable_files_list.items.len == 1) {
                input = completable_files_list.items[0];
            }

            return .{
                .completable_files_list = completable_files_list,
                .input = input,
                .cmd_prefix = cmd_prefix,
            };
        }

        if (std.mem.findScalarLast(
            u8,
            input,
            '/',
        )) |dir_path_idx| {
            const dir_path = input[0 .. dir_path_idx + 1];
            completable_files_list = try self.cmd_list.filesInPath(dir_path, false);

            input = input[dir_path_idx + 1 ..];
            cmd_prefix = raw_input[0 .. last_space_idx + 1 + dir_path_idx + 1];

            return .{
                .completable_files_list = completable_files_list,
                .input = input,
                .cmd_prefix = cmd_prefix,
            };
        }

        completable_files_list = try self.cmd_list.filesInPath(".", false);

        return .{
            .completable_files_list = completable_files_list,
            .input = input,
            .cmd_prefix = cmd_prefix,
        };
    }

    fn handleCompletableCommands(
        self: *Completions,
        raw_input: []const u8,
    ) !CompletionArgs {
        if (std.mem.startsWith(u8, raw_input, "./")) {
            const completable_files_list =
                try self.cmd_list.filesInPath(".", true);

            return .{
                .completable_files_list = completable_files_list,
                .input = raw_input[2..],
                .cmd_prefix = "./",
            };
        }

        return .{
            // these are the executables from PATH
            .completable_files_list = self.cmd_list.exe_names,
            .input = raw_input,
            .cmd_prefix = "",
        };
    }

    fn buildCompletableFileList(
        self: *Completions,
        raw_input: []const u8,
    ) !CompletionArgs {
        // make a distinction between a command and other strings
        // TODO: will probably need to refactor lexer to run here and handle things like quotes, etc
        if (std.mem.findScalarLast(u8, raw_input, ' ')) |last_space_idx| {
            return self.handleCompletableArguments(raw_input, last_space_idx);
        }
        return self.handleCompletableCommands(raw_input);
    }
};

// TODO: error logging/handling somehow?
// TODO: implement trie or not?
fn callback(
    buf: [*c]const u8,
    lc: [*c]lnoise.linenoiseCompletions,
    ls: [*c]lnoise.struct_linenoiseState,
    data: ?*anyopaque,
) callconv(.c) void {
    const raw_input: []const u8 = std.mem.span(buf);
    if (raw_input.len == 0) return;

    // std.debug.print("\r\nraw_input: *{s}*\r\n", .{raw_input});
    // std.debug.print("\r\nls->buf: {s}\r\n", .{ls.*.buf});

    const self: *Completions = @ptrCast(@alignCast(data.?));

    // clear previous completion's allocated memory
    _ = self.callback_arena.reset(.retain_capacity);
    const arena_allocator = self.callback_arena.allocator();

    var completion_list = std.ArrayList([]const u8).empty;

    const completable = self.buildCompletableFileList(raw_input) catch return;
    const completable_files_list = completable.completable_files_list;
    const input = completable.input;
    const cmd_prefix = completable.cmd_prefix;

    for (completable_files_list.items) |completable_filename| {
        if (std.mem.startsWith(u8, completable_filename, input)) {
            completion_list.append(arena_allocator, completable_filename) catch continue;
        }
    }

    if (completion_list.items.len < 2) {
        if (completion_list.items.len == 1) {
            const item = completion_list.items[0];
            const suffix = if (std.mem.endsWith(u8, item, "/")) "" else " ";
            const exe_cmd = buildCommand(
                arena_allocator,
                completion_list.items[0],
                cmd_prefix,
                suffix,
            ) catch return;

            lnoise.linenoiseAddCompletion(lc, exe_cmd.ptr);
        }
        return;
    }

    const lcp = findCommonLongestPrefix(completion_list);

    // always add lcp as first completion entry for multiple completions
    const exe_cmd = buildCommand(
        arena_allocator,
        lcp,
        cmd_prefix,
        "",
    ) catch return;
    lnoise.linenoiseAddCompletion(lc, exe_cmd.ptr);

    if (ls.*.in_completion == 0) {
        ls.*.multi_completions = 1;
        return;
    }

    for (completion_list.items) |comp_item| {
        const cmp_cmd = buildCommand(
            arena_allocator,
            comp_item,
            "",
            "",
        ) catch continue;
        lnoise.linenoiseAddCompletion(lc, cmp_cmd.ptr);
    }
}

fn findCommonLongestPrefix(completion_list: std.ArrayList([]const u8)) []const u8 {
    const first = completion_list.items[0];
    const last = completion_list.getLast();

    const len = @min(first.len, last.len);

    var idx: usize = 0;

    while (idx < len) : (idx += 1) {
        if (first[idx] != last[idx]) break;
    }

    return first[0..idx];
}

fn buildCommand(
    allocator: std.mem.Allocator,
    exe_cmd: []const u8,
    cmd_prefix: []const u8,
    cmd_suffix: []const u8,
) ![:0]const u8 {
    const len = exe_cmd.len + cmd_prefix.len + cmd_suffix.len;
    const printbuf = try allocator.alloc(u8, len + 1);
    return try std.mem.printSentinel(
        printbuf,
        "{s}{s}{s}",
        .{ cmd_prefix, exe_cmd, cmd_suffix },
        0,
    );
}
