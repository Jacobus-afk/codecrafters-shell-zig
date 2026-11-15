const std = @import("std");

const sys = @import("system.zig");
const exe = @import("executable.zig");
// const builtin_cmds = @import("builtin_cmds.zig");
// const BuiltinType = @import("builtin_cmds.zig").Type;
pub const BuiltinType = enum { exit, echo, type, pwd, cd, unknown };

const ArgState = enum { single_quoted, double_quoted, separator, normal, escaped };

const TokenType = enum { command, argument, redirection };

const CommandType = enum { builtin, executable, notfound, empty, unknown };

const Argument = struct {
    token_type: TokenType = .argument,
    command_type: CommandType = .unknown,
    builtin_type: BuiltinType = .unknown,
    executable: ?exe.Executable = null,
    string: []const u8 = "",

    // pub fn init() {
    //
    // }
    fn handleCommandPermutations(self: *Argument, ctx: *sys.System, path: []const u8) !void {
        if (std.meta.stringToEnum(BuiltinType, self.string)) |cmd_enum| {
            self.command_type = .builtin;
            self.builtin_type = cmd_enum;
            return;
        }

        if (try exe.find(ctx, path, self.string)) |executable| {
            self.command_type = .executable;
            self.executable = executable;
            return;
        }

        self.command_type = .notfound;
    }

    pub fn deinit(self: *Argument) void {
        if (self.executable) |*executable| {
            executable.deinit();
        }
    }
};

pub const Command = struct {
    ctx: *sys.System,
    arena: std.heap.ArenaAllocator,
    cmd_string: []const u8 = "", // deprecated
    args_string: []const u8 = "",
    args: std.ArrayList([]const u8) = .empty,
    cmd_type: CommandType = .unknown, // deprecated
    executable: ?exe.Executable = null,
    builtin: BuiltinType = .unknown,
    arguments: std.ArrayList(Argument) = .empty,

    pub fn init(
        ctx: *sys.System,
    ) Command {
        const arena = std.heap.ArenaAllocator.init(ctx.allocator);

        return .{
            .ctx = ctx,
            .arena = arena,
        };
    }

    pub fn lexCommand(
        self: *Command,
        // path: []const u8,
        command: []const u8,
    ) !void {
        const arena_allocator = self.arena.allocator();

        const path = self.ctx.env_map.get("PATH") orelse "";

        // var it = std.mem.tokenizeScalar(u8, command, ' ');

        if (command.len == 0) {
            const cmd_arg = Argument{
                .token_type = .command,
                .command_type = .empty,
            };

            try self.arguments.append(arena_allocator, cmd_arg);
            return;
        }

        // self.cmd_string = it.next() orelse {
        //     self.cmd_type = .empty;
        //     return;
        // };

        var parsed_arg = std.ArrayList(u8).empty;

        var arg_state = ArgState.normal;
        var prev_arg_state = ArgState.normal;

        for (command) |char| {
            const resp = updateArgState(char, &arg_state, &prev_arg_state);
            if (resp.skip_character) continue;

            // try self.ctx.stdout.print("state {any}, prev_state {any}, char {c}\n", .{arg_state, prev_arg_state, char});
            if (arg_state == .separator) {
                var arg = Argument{
                    .string = try parsed_arg.toOwnedSlice(arena_allocator),
                };

                if (self.arguments.items.len == 0) {
                    try arg.handleCommandPermutations(self.ctx, path);
                }
                try self.arguments.append(arena_allocator, arg);

                // deprecated
                try self.args.append(
                    arena_allocator,
                    try parsed_arg.toOwnedSlice(arena_allocator),
                );
            } else {
                try parsed_arg.append(arena_allocator, char);
            }
        }

        if (parsed_arg.items.len > 0) {
            var arg = Argument{
                .string = try parsed_arg.toOwnedSlice(arena_allocator),
            };
            if (self.arguments.items.len == 0) {
                try arg.handleCommandPermutations(self.ctx, path);
            }

            try self.arguments.append(arena_allocator, arg);

            // deprecated
            try self.args.append(
                arena_allocator,
                try parsed_arg.toOwnedSlice(arena_allocator),
            );
        }

        _ = self.args.orderedRemove(0);

        try buildArgsString(self, arena_allocator);

        // for (self.args.items) |arg| {
        //     try self.ctx.stdout.print("{s}\n", .{arg});
        // }

        // if (std.meta.stringToEnum(BuiltinType, self.cmd_string)) |cmd_enum| {
        //     self.cmd_type = .builtin;
        //     self.builtin = cmd_enum;
        //     return;
        // }
        //
        // if (try exe.find(self.ctx, path, self.cmd_string)) |executable| {
        //     self.cmd_type = .executable;
        //     self.executable = executable;
        //     return;
        // }
        //
        // self.cmd_type = .notfound;
    }

    fn buildArgsString(self: *Command, arena_allocator: std.mem.Allocator) !void {
        var parsed_args_string = std.ArrayList(u8).empty;
        if (self.arguments.items.len < 2) return;

        try parsed_args_string.appendSlice(arena_allocator, self.arguments.items[1].string);
        var idx: usize = 2;
        while (idx < self.arguments.items.len) : (idx += 1) {
            try parsed_args_string.append(arena_allocator, ' ');
            try parsed_args_string.appendSlice(arena_allocator, self.arguments.items[idx].string);
        }

        self.args_string = try parsed_args_string.toOwnedSlice(arena_allocator);
    }

    fn updateArgState(char: u8, arg_state: *ArgState, prev_arg_state: *ArgState) struct { skip_character: bool } {
        if (arg_state.* == .escaped) {
            if (prev_arg_state.* == .separator) {
                arg_state.* = .normal;
            } else arg_state.* = prev_arg_state.*;

            return .{ .skip_character = false };
        }
        switch (char) {
            '\\' => {
                if (arg_state.* == .single_quoted) return .{ .skip_character = false };

                prev_arg_state.* = arg_state.*;
                arg_state.* = .escaped;
                return .{ .skip_character = true };
            },

            '"' => {
                if (arg_state.* == .single_quoted) {
                    return .{ .skip_character = false };
                }

                if (arg_state.* != .double_quoted) {
                    arg_state.* = .double_quoted;
                    // bump the char iteration. we dont want to store the "
                    return .{ .skip_character = true };
                }

                arg_state.* = .normal;
                return .{ .skip_character = true };
            },

            '\'' => {
                if (arg_state.* == .double_quoted) {
                    return .{ .skip_character = false };
                }

                if (arg_state.* != .single_quoted) {
                    arg_state.* = .single_quoted;
                    return .{ .skip_character = true };
                }

                arg_state.* = .normal;
                return .{ .skip_character = true };
            },

            ' ', '\n', '\t' => {
                // std.debug.print("got a separator", .{});
                if (arg_state.* == .separator) return .{ .skip_character = true };

                if (arg_state.* == .single_quoted or arg_state.* == .double_quoted) {
                    return .{ .skip_character = false };
                }

                arg_state.* = .separator;
            },

            else => {
                if (arg_state.* != .single_quoted and arg_state.* != .double_quoted) arg_state.* = .normal;
            },
        }
        return .{ .skip_character = false };
    }

    pub fn deinit(self: *Command) void {
        for (self.arguments.items) |*arg| {
            arg.deinit();
        }

        self.args.deinit(self.arena.allocator());
        self.arguments.deinit(self.arena.allocator());

        if (self.executable) |*executable| {
            executable.deinit();
        }
        self.arena.deinit();
    }
};
