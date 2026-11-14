const std = @import("std");

const sys = @import("system.zig");
const exe = @import("executable.zig");
const builtin_cmds = @import("builtin_cmds.zig");

const ArgumentState = enum { single_quoted, double_quoted, separator, normal, escaped };

const CommandType = enum { builtin, executable, notfound, empty, unknown };

pub const Command = struct {
    ctx: *sys.System,
    arena: std.heap.ArenaAllocator,
    cmd_string: []const u8 = "",
    args_string: []const u8 = "",
    args: std.ArrayList([]const u8) = .empty,
    cmd_type: CommandType = .unknown,
    executable: ?exe.Executable = null,
    builtin: builtin_cmds.Types = .unknown,

    pub fn init(
        ctx: *sys.System,
    ) Command {
        const arena = std.heap.ArenaAllocator.init(ctx.allocator);

        return .{
            .ctx = ctx,
            .arena = arena,
        };
    }

    pub fn parseCommand(
        self: *Command,
        // path: []const u8,
        command: []const u8,
    ) !void {
        const arena_allocator = self.arena.allocator();

        const path = self.ctx.env_map.get("PATH") orelse "";

        // much simpler. probably fine to reason about all edge cases for parsing single and double quotes, but
        // holy shit it's annoying..
        // *edit cool idea except it doesnt cater for single quotes inside double quotes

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

        // const full_args_string = it.rest();
        var parsed_arg_with_literals = std.ArrayList(u8).empty;
        // var parsed_args_string = std.ArrayList(u8).empty;

        var arg_state = ArgumentState.normal;
        var prev_arg_state = ArgumentState.normal;

        for (command) |char| {
            const resp = updateArgState(char, &arg_state, &prev_arg_state);
            if (resp.skip_character) continue;

            // switch (arg_state) {
            //     .single_quoted => {},
            //     .double_quoted => {},
            //     .separator => {},
            //     .normal => {},
            // }
            // try self.ctx.stdout.print("state {any}, prev_state {any}, char {c}\n", .{arg_state, prev_arg_state, char});
            if (arg_state == .separator) {
                try self.args.append(
                    arena_allocator,
                    try parsed_arg_with_literals.toOwnedSlice(arena_allocator),
                );
                // try parsed_args_string.append(arena_allocator, char);
            } else {
                // try self.ctx.stdout.print("appending: {c}\n", .{char});
                try parsed_arg_with_literals.append(arena_allocator, char);
                // try parsed_args_string.append(arena_allocator, char);
            }

            // switch (char) {
            //     '"' => {
            //         if (arg_state == .single_quoted) {
            //             try parsed_arg_with_literals.append(arena_allocator, char);
            //             try parsed_args_string.append(arena_allocator, char);
            //             continue;
            //         }
            //
            //         if (arg_state != .double_quoted) {
            //             arg_state = .double_quoted;
            //             continue;
            //         }
            //
            //         arg_state = .normal;
            //     },
            //
            //     '\'' => {
            //         if (arg_state == .double_quoted) {
            //             try parsed_arg_with_literals.append(arena_allocator, char);
            //             try parsed_args_string.append(arena_allocator, char);
            //             continue;
            //         }
            //
            //         if (arg_state != .single_quoted) {
            //             arg_state = .single_quoted;
            //             continue;
            //         }
            //
            //         arg_state = .normal;
            //     },
            //
            //     ' ' => {
            //         if (arg_state == .separator) continue;
            //
            //         if (arg_state == .single_quoted or arg_state == .double_quoted) {
            //             try parsed_arg_with_literals.append(arena_allocator, char);
            //             try parsed_args_string.append(arena_allocator, char);
            //             continue;
            //         }
            //
            //         try self.args.append(
            //             arena_allocator,
            //             try parsed_arg_with_literals.toOwnedSlice(arena_allocator),
            //         );
            //         try parsed_args_string.append(arena_allocator, char);
            //
            //         arg_state = .separator;
            //     },
            //     else => {
            //         try parsed_arg_with_literals.append(arena_allocator, char);
            //         try parsed_args_string.append(arena_allocator, char);
            //         if (arg_state != .single_quoted and arg_state != .double_quoted) arg_state = .normal;
            //     },
            // }
        }

        if (parsed_arg_with_literals.items.len > 0) {
            try self.args.append(
                arena_allocator,
                try parsed_arg_with_literals.toOwnedSlice(arena_allocator),
            );
        }

        // self.args_string = try parsed_args_string.toOwnedSlice(arena_allocator);

        self.cmd_string = self.args.orderedRemove(0);

        try buildArgsString(self, arena_allocator);

        // for (self.args.items) |arg| {
        //     try self.ctx.stdout.print("{s}\n", .{arg});
        // }

        if (std.meta.stringToEnum(builtin_cmds.Types, self.cmd_string)) |cmd_enum| {
            self.cmd_type = .builtin;
            self.builtin = cmd_enum;
            return;
        }

        if (try exe.find(self.ctx, path, self.cmd_string)) |executable| {
            self.cmd_type = .executable;
            self.executable = executable;
            return;
        }

        self.cmd_type = .notfound;
    }

    fn buildArgsString(self: *Command, arena_allocator: std.mem.Allocator) !void {
        var parsed_args_string = std.ArrayList(u8).empty;
        if (self.args.items.len < 1) return;

        try parsed_args_string.appendSlice(arena_allocator, self.args.items[0]);
        var idx: usize = 1;
        while (idx < self.args.items.len) : (idx += 1) {
            try parsed_args_string.append(arena_allocator, ' ');
            try parsed_args_string.appendSlice(arena_allocator, self.args.items[idx]);
        }

        self.args_string = try parsed_args_string.toOwnedSlice(arena_allocator);

    }

    fn updateArgState(char: u8, arg_state: *ArgumentState, prev_arg_state: *ArgumentState) struct { skip_character: bool } {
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

            ' ' => {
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
        self.args.deinit(self.arena.allocator());

        if (self.executable) |*executable| {
            executable.deinit();
        }
        self.arena.deinit();
    }
};
