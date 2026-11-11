const std = @import("std");

const LoopControls = enum { exit, handled, notfound, unknown };

const BuiltinCommands = enum { exit, echo, type, pwd, cd, unknown };

const ArgumentState = enum { word_pending, single_quoted, double_quoted, space, available };

const CommandType = enum { builtin, executable, notfound, empty, unknown };

const Loop = struct {
    control: LoopControls,
};

const SystemContext = struct {
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
    stdin: *std.Io.Reader,
    allocator: std.mem.Allocator,
    io: std.Io,
    env_map: *std.process.Environ.Map,
};

const CommandContext = struct {
    ctx: *SystemContext,
    arena: std.heap.ArenaAllocator,
    cmd_string: []const u8 = "",
    args_string: []const u8 = "",
    args: std.ArrayList([]const u8) = .empty,
    cmd_type: CommandType = .unknown,
    executable: ?Executable = null,
    builtin: BuiltinCommands = .unknown,

    pub fn init(
        ctx: *SystemContext,
    ) CommandContext {
        const arena = std.heap.ArenaAllocator.init(ctx.allocator);

        return .{
            .ctx = ctx,
            .arena = arena,
        };
    }

    pub fn parseCommand(
        self: *CommandContext,
        // path: []const u8,
        command: []const u8,
    ) !void {
        const arena_allocator = self.arena.allocator();

        const path = self.ctx.env_map.get("PATH") orelse "";

        // much simpler. probably fine to reason about all edge cases for parsing single and double quotes, but
        // holy shit it's annoying.. cool idea except it doesnt cate for single quotes inside double quotes
        
        // var args_it = try std.process.Args.IteratorGeneral(.{ .single_quotes = false })
        //     .init(arena_allocator, command);
        //
        // self.cmd_string = args_it.next() orelse {
        //     self.cmd_type = .empty;
        //     return;
        // };
        //
        // while (args_it.next()) |arg| {
        //     // try self.ctx.stdout.print("{s}\n", .{arg});
        //     try self.args.append(arena_allocator, arg);
        // }
        //
        // self.args_string = try std.mem.joinZ(arena_allocator," ", self.args.items);

        var it = std.mem.tokenizeScalar(u8, command, ' ');

        self.cmd_string = it.next() orelse {
            self.cmd_type = .empty;
            return;
        };

        const full_args_string = it.rest();
        var parsed_arg_with_literals = std.ArrayList(u8).empty;
        var parsed_args_string = std.ArrayList(u8).empty;

        var arg_state = ArgumentState.available;

        for (full_args_string) |char| {
            switch (char) {
                '"' => {
                    if (arg_state == .single_quoted) {
                        try parsed_arg_with_literals.append(arena_allocator, char);
                        try parsed_args_string.append(arena_allocator, char);
                        continue;
                    }

                    if (arg_state != .double_quoted) {
                        arg_state = .double_quoted;
                        continue;
                    }

                    arg_state = .available;
                },

                '\'' => {
                    if (arg_state == .double_quoted) {
                        try parsed_arg_with_literals.append(arena_allocator, char);
                        try parsed_args_string.append(arena_allocator, char);
                        continue;
                    }

                    if (arg_state != .single_quoted) {
                        arg_state = .single_quoted;
                        continue;
                    }

                    arg_state = .available;
                },

                ' ' => {
                    if (arg_state == .space) continue;

                    if (arg_state == .single_quoted or arg_state == .double_quoted) {
                        try parsed_arg_with_literals.append(arena_allocator, char);
                        try parsed_args_string.append(arena_allocator, char);
                        continue;
                    }

                    try self.args.append(
                        arena_allocator,
                        try parsed_arg_with_literals.toOwnedSlice(arena_allocator),
                    );
                    try parsed_args_string.append(arena_allocator, char);

                    arg_state = .space;
                },
                else => {
                    try parsed_arg_with_literals.append(arena_allocator, char);
                    try parsed_args_string.append(arena_allocator, char);
                    if (arg_state != .single_quoted and arg_state != .double_quoted) arg_state = .word_pending;
                },
            }
        }

        if (parsed_arg_with_literals.items.len > 0) {
            try self.args.append(
                arena_allocator,
                try parsed_arg_with_literals.toOwnedSlice(arena_allocator),
            );
        }

        self.args_string = try parsed_args_string.toOwnedSlice(arena_allocator);

        if (std.meta.stringToEnum(BuiltinCommands, self.cmd_string)) |cmd_enum| {
            self.cmd_type = .builtin;
            self.builtin = cmd_enum;
            return;
        }

        if (try findExecutable(self.ctx, path, self.cmd_string)) |exe| {
            self.cmd_type = .executable;
            self.executable = exe;
            return;
        }

        self.cmd_type = .notfound;
    }

    pub fn deinit(self: *CommandContext) void {
        self.args.deinit(self.arena.allocator());

        if (self.executable) |*exe| {
            exe.deinit();
        }
        self.arena.deinit();
    }
};

const Executable = struct {
    gpa: std.mem.Allocator,
    name: []const u8,
    path: []const u8,

    pub fn deinit(self: Executable) void {
        self.gpa.free(self.path);
    }
};

pub fn main(init: std.process.Init) !void {
    var stdin_buffer: [4096]u8 = undefined;
    var stdout_file_writer = std.Io.File.stdout().writer(init.io, &.{});
    var stderr_file_writer = std.Io.File.stderr().writer(init.io, &.{});
    var stdin_reader = std.Io.File.stdin().readerStreaming(init.io, &stdin_buffer);

    var ctx: SystemContext = .{
        .stdout = &stdout_file_writer.interface,
        .stderr = &stderr_file_writer.interface,
        .stdin = &stdin_reader.interface,
        .allocator = init.gpa,
        .io = init.io,
        .env_map = init.environ_map,
    };

    while (true) {
        try ctx.stdout.print("$ ", .{});

        const command = try ctx.stdin.takeDelimiter('\n') orelse break;

        var command_ctx = CommandContext.init(&ctx);
        defer command_ctx.deinit();
        try command_ctx.parseCommand(command);

        const loop = try executeCommand(&command_ctx);

        switch (loop.control) {
            .exit => break,
            .handled => continue,
            .notfound => {
                try ctx.stdout.print("{s}: command not found\n", .{command});
            },
            else => {
                try ctx.stderr.print("{s}: unknown state. shouldnt get here\n", .{command});
            },
        }
    }
}

pub fn executeCommand(
    command_ctx: *CommandContext,
) !Loop {
    switch (command_ctx.cmd_type) {
        .empty => return Loop{ .control = .handled },
        .builtin => {
            switch (command_ctx.builtin) {
                .exit => return Loop{ .control = .exit },
                .echo => return echoCmd(command_ctx.ctx, command_ctx.args_string),
                .type => return typeCmd(command_ctx.ctx, command_ctx.args),
                .pwd => return pwdCmd(command_ctx.ctx),
                .cd => return cdCmd(command_ctx.ctx, command_ctx.args),
                else => return Loop{ .control = .unknown },
            }
        },
        .executable => return runExecutable(command_ctx),
        .notfound => return Loop{ .control = .notfound },
        else => return Loop{ .control = .unknown },
    }
}

pub fn runExecutable(command_ctx: *CommandContext) !Loop {
    var args = try command_ctx.args.clone(command_ctx.ctx.allocator);
    defer args.deinit(command_ctx.ctx.allocator);
    const i: usize = 0;
    if (command_ctx.executable) |exe| {
        // to do this without ArrayList
        //
        // const args = [][]const u8{"-la", "/tmp"};
        // const command = []const u8{"ls"};
        // const argv = try allocator.alloc([]const u8, args.len + 1);
        // defer allocator.free(argv);
        // argv[0] = command;
        // @memcpy(argv[1..], args);

        try args.insert(command_ctx.ctx.allocator, i, exe.name);

        const result = try std.process.run(command_ctx.ctx.allocator, command_ctx.ctx.io, .{
            .argv = args.items,
        });
        defer command_ctx.ctx.allocator.free(result.stdout);
        defer command_ctx.ctx.allocator.free(result.stderr);

        try command_ctx.ctx.stdout.print("{s}", .{result.stdout});
        return Loop{ .control = .handled };
    }

    return Loop{ .control = .unknown };
}

pub fn cdCmd(
    ctx: *SystemContext,
    args: std.ArrayList([]const u8),
) !Loop {
    if (args.items.len != 1) {
        try ctx.stdout.print("cd: too many arguments", .{});
        return Loop{ .control = .handled };
    }
    const home = ctx.env_map.get("HOME") orelse "~";

    var path = args.items[0];
    if (std.mem.eql(u8, path, "~")) {
        path = home;
    }

    std.process.setCurrentPath(ctx.io, path) catch {
        try ctx.stdout.print("cd: {s}: No such file or directory\n", .{path});
    };
    return Loop{ .control = .handled };
}

pub fn pwdCmd(
    ctx: *SystemContext,
) !Loop {
    // so both implementations use the arbitrary max_path_bytes
    // better would be to dynamically assign space based on the lenght?
    //
    // const out_buffer = try ctx.allocator.alloc(u8, std.Io.Dir.max_path_bytes);
    // defer ctx.allocator.free(out_buffer);
    // const cwd = std.Io.Dir.cwd();
    // const len = try cwd.realPath(ctx.io, out_buffer);
    // try ctx.stdout.print("{s}\n", .{out_buffer[0..len]});
    const cwd = try std.process.currentPathAlloc(ctx.io, ctx.allocator);
    defer ctx.allocator.free(cwd);
    try ctx.stdout.print("{s}\n", .{cwd});

    return Loop{
        .control = .handled,
    };
}

pub fn echoCmd(
    ctx: *SystemContext,
    args_string: []const u8,
) !Loop {
    try ctx.stdout.print("{s}\n", .{args_string});

    return Loop{
        .control = .handled,
    };
}

pub fn typeCmd(
    ctx: *SystemContext,
    args: std.ArrayList([]const u8),
) !Loop {
    const path = ctx.env_map.get("PATH") orelse "";

    for (args.items) |arg| {
        const cmd = std.meta.stringToEnum(BuiltinCommands, arg);

        if (cmd != null) {
            try ctx.stdout.print("{s} is a shell builtin\n", .{arg});
        } else {
            if (try findExecutable(ctx, path, arg)) |exe| {
                defer exe.deinit();
                try ctx.stdout.print("{s} is {s}\n", .{ exe.name, exe.path });
            } else {
                try ctx.stdout.print("{s}: not found\n", .{arg});
            }
        }
    }

    return Loop{
        .control = .handled,
    };
}

pub fn findExecutable(
    ctx: *SystemContext,
    path: []const u8,
    target: []const u8,
) !?Executable {
    var iter_path = std.mem.splitScalar(u8, path, std.fs.path.delimiter);
    while (iter_path.next()) |dir_path| {
        const cmd_path = try std.fs.path.join(ctx.allocator, &.{ dir_path, target });
        var owned = true;
        defer if (owned) ctx.allocator.free(cmd_path);

        std.Io.Dir.accessAbsolute(ctx.io, cmd_path, .{}) catch continue;

        const dir = std.Io.Dir.openDirAbsolute(ctx.io, dir_path, .{}) catch continue;
        // get dir
        const file_stats = std.Io.Dir.statFile(dir, ctx.io, target, .{}) catch continue;

        if (file_stats.kind == .file and (@backingInt(file_stats.permissions) & 0o111) != 0) {
            owned = false;
            return .{
                .gpa = ctx.allocator,
                .name = target,
                .path = cmd_path,
            };
        }
    }
    return null;
}
