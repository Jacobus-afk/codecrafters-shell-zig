const std = @import("std");
const BuiltinKind = @import("system.zig").BuiltinKind;
const System = @import("system.zig").System;

// pub const Executable = struct {
//     // TODO: use arena allocator
//     allocator: std.mem.Allocator,
//     name: []const u8,
//     // path: []const u8,
//
//     pub fn init(
//         io: std.Io,
//         allocator: std.mem.Allocator,
//         path: []const u8,
//         target: []const u8,
//     ) !?Executable {
//         if (try find(io, allocator, path, target)) |cmd_path| {
//             allocator.free(cmd_path);
//             return .{
//                 .allocator = allocator,
//                 .name = target,
//             };
//         }
//
//         return null;
//     }
//
//     // TODO: handle exceptions better
//     // pub fn find(
//     //     io: std.Io,
//     //     allocator: std.mem.Allocator,
//     //     path: []const u8,
//     //     target: []const u8,
//     // ) !?Executable {
//     //     var iter_path = std.mem.splitScalar(u8, path, std.fs.path.delimiter);
//     //     while (iter_path.next()) |dir_path| {
//     //         // const cmd_path = try std.fs.path.join(allocator, &.{ dir_path, target });
//     //         // var owned = true;
//     //         // defer if (owned) allocator.free(cmd_path);
//     //
//     //         // std.Io.Dir.accessAbsolute(io, cmd_path, .{}) catch continue;
//     //
//     //         // const dir = std.Io.Dir.openDirAbsolute(io, dir_path, .{}) catch continue;
//     //         const dir = if (std.mem.startsWith(u8, dir_path, "/"))
//     //             std.Io.Dir.openDirAbsolute(io, dir_path, .{}) catch continue
//     //         else
//     //             std.Io.Dir.cwd().openDir(io, dir_path, .{}) catch continue;
//     //
//     //         if (isExecutable(io, dir, target)) {
//     //             // owned = false;
//     //             return .{
//     //                 .allocator = allocator,
//     //                 .name = target,
//     //                 // .path = cmd_path,
//     //             };
//     //         }
//     //     }
//     //     return null;
//     // }
//
//     // pub fn deinit(self: Executable) void {
//     //     self.allocator.free(self.path);
//     // }
// };

pub const CommandList = struct {
    io: std.Io,
    exe_names: std.ArrayList([]const u8) = .empty,
    arena: std.heap.ArenaAllocator,

    pub fn init(
        io: std.Io,
        allocator: std.mem.Allocator,
        path: []const u8,
    ) !CommandList {
        const arena = std.heap.ArenaAllocator.init(allocator);

        var cmd_list = CommandList{
            .io = io,
            .arena = arena,
        };
        const arena_allocator = cmd_list.arena.allocator();

        inline for (comptime std.enums.values(BuiltinKind)) |cmd| {
            try put(arena_allocator, &cmd_list.exe_names, cmd.name());
        }

        var iter_path = std.mem.splitScalar(u8, path, std.fs.path.delimiter);
        while (iter_path.next()) |dir_path| {
            const dir = std.Io.Dir.openDirAbsolute(
                io,
                dir_path,
                .{ .iterate = true },
            ) catch continue;
            defer dir.close(io);

            try cmd_list.dirFileIterator(
                arena_allocator,
                dir,
                &cmd_list.exe_names,
                true,
            );
        }

        return cmd_list;
    }

    pub fn filesInPath(
        self: *CommandList,
        dir_path: []const u8,
        do_executable_check: bool,
    ) !std.ArrayList([]const u8) {
        const arena_allocator = self.arena.allocator();
        var path_files_list = std.ArrayList([]const u8).empty;

        const dir = if (std.mem.startsWith(u8, dir_path, "/"))
            try std.Io.Dir.openDirAbsolute(self.io, dir_path, .{ .iterate = true })
        else
            try std.Io.Dir.cwd().openDir(self.io, dir_path, .{ .iterate = true });

        defer dir.close(self.io);

        try self.dirFileIterator(
            arena_allocator,
            dir,
            &path_files_list,
            do_executable_check,
        );

        return path_files_list;
    }

    fn dirFileIterator(
        self: *CommandList,
        allocator: std.mem.Allocator,
        dir: std.Io.Dir,
        file_list: *std.ArrayList([]const u8),
        do_executable_check: bool,
    ) !void {
        var iter_dir = dir.iterate();

        while (try iter_dir.next(self.io)) |entry| {
            const executable_check =
                if (do_executable_check) isExecutable(self.io, dir, entry.name) else true;

            if (entry.kind == .file and executable_check) {
                const name_dupe = try allocator.dupe(u8, entry.name);

                try put(allocator, file_list, name_dupe);
            } else if (entry.kind == .directory) {
                const len = entry.name.len + 1;
                const printbuf = try allocator.alloc(u8, len);
                const name_dupe = try std.mem.print(printbuf, "{s}/", .{entry.name});

                try put(allocator, file_list, name_dupe);
            }
        }
    }

    fn compareFn(lhs: []const u8, rhs: []const u8) std.math.Order {
        // return std.ascii.orderIgnoreCase(lhs, rhs);
        return std.mem.order(u8, lhs, rhs);
    }

    fn put(
        allocator: std.mem.Allocator,
        exe_list: *std.ArrayList([]const u8),
        cmd_name: []const u8,
    ) !void {
        // stealing this from https://github.com/CogitatorTech/ordered/blob/main/src/ordered/sorted_set.zig#L46
        const idx = std.sort.lowerBound([]const u8, exe_list.items, cmd_name, compareFn);

        // std.sort.lowerBound returns items.len if no items element is .lt cmd_name
        // also check for duplicates
        if (idx < exe_list.items.len and compareFn(exe_list.items[idx], cmd_name) == .eq) {
            return;
        }

        try exe_list.insert(allocator, idx, cmd_name);
    }

    pub fn deinit(self: *CommandList) void {
        self.arena.deinit();
    }
};

pub fn find(
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
    target: []const u8,
) !?[]const u8 {
    var iter_path = std.mem.splitScalar(u8, path, std.fs.path.delimiter);
    while (iter_path.next()) |dir_path| {
        const dir = if (std.mem.startsWith(u8, dir_path, "/"))
            std.Io.Dir.openDirAbsolute(io, dir_path, .{}) catch continue
        else
            std.Io.Dir.cwd().openDir(io, dir_path, .{}) catch continue;

        defer dir.close(io);

        if (isExecutable(io, dir, target)) {
            const cmd_path = try std.fs.path.join(allocator, &.{ dir_path, target });

            return cmd_path;
        }
    }
    return null;
}

fn isExecutable(
    io: std.Io,
    dir: std.Io.Dir,
    sub_path: []const u8,
) bool {
    const file_stats = std.Io.Dir.statFile(dir, io, sub_path, .{}) catch
        return false;

    if (file_stats.kind == .file and (@backingInt(file_stats.permissions) & 0o111) != 0)
        return true;

    return false;
}
