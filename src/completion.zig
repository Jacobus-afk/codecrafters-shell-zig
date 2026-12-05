const std = @import("std");
const lnoise = @import("linenoise");

const CommandList = @import("executable.zig").CommandList;

// var g_cmd_list: *CommandList = undefined;

pub const Completions = struct {
    cmd_list: CommandList,
    arena: std.heap.ArenaAllocator,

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

        // for (exe_list.names.items) |name| {
        //     std.debug.print("{s}\n", .{name});
        // }
        // g_cmd_list = &cmd_list;
        const arena = std.heap.ArenaAllocator.init(allocator);

        const completions = Completions{
            .cmd_list = cmd_list,
            .arena = arena,
        };

        return completions;
    }

    // Can't register the callback in the struct init, because the value used inside there is a local
    // variable. There's only a pointer to the actual object available after it is returned
    pub fn register(self: *Completions) void {
        lnoise.linenoiseSetMultiLine(1);
        lnoise.linenoiseSetCompletionCallback(callback, self);
    }

    // TODO: error logging/handling somehow?
    // TODO: implement trie or not?
    pub fn prompt(self: *Completions) [*c]u8 {
        _ = self;
        return lnoise.linenoise("$ ");
    }

    pub fn deinit(self: *Completions) void {
        self.cmd_list.deinit();
        self.arena.deinit();
    }
};

fn callback(
    buf: [*c]const u8,
    lc: [*c]lnoise.linenoiseCompletions,
    ls: [*c]lnoise.struct_linenoiseState,
    data: ?*anyopaque,
) callconv(.c) void {
    const raw_input = std.mem.span(buf);
    if (raw_input.len == 0) return;

    const self: *Completions = @ptrCast(@alignCast(data));
    // const cmd_list = &self.cmd_list;
    _ = self.arena.reset(.retain_capacity);

    const arena_allocator = self.arena.allocator();
    // const arena_allocator = std.heap.page_allocator;
    // const arena_allocator = g_cmd_list.arena.allocator();
    var completion_list = std.ArrayList([]const u8).empty;
    var exe_names: std.ArrayList([]const u8) = undefined;
    var input: []const u8 = undefined;
    var cmd_prefix: []const u8 = "";

    if (std.mem.startsWith(u8, raw_input, "./")) {
        exe_names = self.cmd_list.exesInCurrentDir() catch return;
        // for (exe_names.items) |exe_cmd| {
        //     std.debug.print("{s}\n", .{exe_cmd});
        // }
        cmd_prefix = "./";
        input = raw_input[2..];
    } else {
        // exe_names = self.*.cmd_list.exe_names;
        exe_names = self.cmd_list.exe_names;
        input = raw_input;
    }

    for (exe_names.items) |exe_cmd| {
        if (std.mem.startsWith(u8, exe_cmd, input)) {
            completion_list.append(arena_allocator, exe_cmd) catch continue;
        }
    }

    if (completion_list.items.len < 2) {
        if (completion_list.items.len == 1) {
            const exe_cmd = buildCommand(
                arena_allocator,
                completion_list.items[0],
                cmd_prefix,
                " ",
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
    const printbuf = try allocator.alloc(u8, 64);
    return try std.mem.printSentinel(
        printbuf,
        "{s}{s}{s}",
        .{ cmd_prefix, exe_cmd, cmd_suffix },
        0,
    );
}
