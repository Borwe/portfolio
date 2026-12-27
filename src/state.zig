const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const ArrayList = std.array_list.Managed;
const c = std.c;
const md = @import("md_parser.zig");
const fs = @import("files.zig");
const File = fs.File;

const Errors = error{IndexMD_Missing};

const MAX_FILE_LEN: comptime_int = switch (@TypeOf(std.c.MAXNAMLEN)) {
    comptime_int => std.c.MAXNAMLEN,
    else => 256,
};

const DEFAULT_INDEX_HTML =
    \\<!DOCTYPE html>
    \\<html>
    \\  <body>
    \\  </body>
    \\</html>
;

const State = @This();
const Self = State;


const DirAction = union(enum) {
    DeleteDir: u32,
    DoNothing: bool,
    CreateDir: [:0]const u8,
    CreateFile: [:0]const u8,
    AppendFile: [:0]const u8,

    fn do(self: *const @This(), _: std.Io) !void {
        switch(self.*){
            .DeleteDir => std.debug.print("Delete Current Dir\n", .{}),
            .DoNothing => std.debug.print("Do nothing\n", .{}),
            .CreateDir => |value| {std.debug.print("Create Dir and cd in: {s}\n", .{value});},
            .CreateFile => |value| {std.debug.print("Creating File: {s}\n", .{value});},
            .AppendFile => |value| {std.debug.print("Appending to last created file: {s}\n", .{value});},
        }
    }
};

allocator: Allocator,
cwd: Io.Dir,
old_files: ArrayList([:0]const u8),
new_files: ArrayList([:0]const u8),
walker: ?Io.Dir.Walker,
events: Io.Queue(DirAction),

pub fn init(allocator: Allocator, dir: Io.Dir) !State {
    const old_files = ArrayList([:0]const u8).init(allocator);
    const new_files = ArrayList([:0]const u8).init(allocator);
    return State{
        .cwd = dir,
        .allocator = allocator,
        .old_files = old_files,
        .new_files = new_files,
        .walker = null,
        .events = .init(try allocator.alloc(DirAction, 20))
    };
}

pub fn readDirs(this: *State, io: std.Io) !void {
    while(true){
        try io.checkCancel();
        
        if (this.walker != null) {
            this.walker.?.deinit();
        }
        this.walker = try this.cwd.walk(this.allocator);

        this.old_files.clearAndFree();
        try this.old_files.appendSlice(this.new_files.items);
        this.new_files.clearAndFree();

        while (this.walker.?.next(io) catch null) |entry| {
            if (entry.kind == .file) {
                try this.new_files.append(entry.path);
            }
        }

        this.analyzeToEmit();
    }
}

fn analyzeToEmit(self: *State) void{
    if(self.new_files.items.len > self.old_files.items.len){
        for(self.new_files.items, 0..)|*new_file, i|{
            _ = i;
            std.debug.print("\nFILE {}\n", .{new_file});
        }
    }
}

/// Parse if there is index.html file
/// if not exists, return stock basic index.html
fn getIndexHtml(this: *State) !ArrayList(u8) {
    const index_html: [:0]const u8 = "index.html";
    var indexFile: ?[:0]const u8 = null;

    var index_html_file = ArrayList(u8).init(this.allocator);
    for (this.new_files.items) |file| {
        if (std.mem.count(u8, file, index_html) > 0) {
            indexFile = file;
        }
    }

    if (indexFile == null) {
        try index_html_file.appendSlice(DEFAULT_INDEX_HTML);
    } else {
        @panic("NOT IMPLEMENTED YET");
    }

    return index_html_file;
}

fn genIndexHtml(this: *State, io: Io) !std.ArrayList(u8) {
    var index_html = try this.getIndexHtml();
    defer index_html.deinit();

    var index_md_file_name: ?[:0]const u8 = null;

    //get index.md file if exists
    const index_md: [:0]const u8 = "index.md";
    for (this.new_files.items) |file| {
        var i = file.len - 1;
        var md_end = index_md.len - 1;
        var is_index = true;
        while (i > 0) {
            if (file[i] != index_md[md_end]) {
                is_index = false;
                break;
            }
            if (md_end == 0 and file[i - 1] == std.fs.path.sep) {
                break;
            } else if (md_end == 0) {
                is_index = false;
                break;
            }
            i -= 1;
            md_end -= 1;
        }
        if (is_index) {
            index_md_file_name = file;
            break;
        }
    }

    if (index_md_file_name == null) {
        return Errors.IndexMD_Missing;
    }

    var index_md_buf = Io.Writer.Allocating.init(this.allocator);
    defer index_md_buf.deinit();
    {
        var index_md_file = try this.cwd.openFile(io, index_md_file_name.?, .{});
        defer index_md_file.close(io);
        var buf: [56]u8 = undefined;
        var index_reader = index_md_file.reader(io, &buf);
        _ = try index_reader.interface.streamRemaining(&index_md_buf.writer);
    }
    return md.transformMd2Html(index_md_buf.written(), this.allocator);
}

pub fn generateWeb(this: *State, io: Io) !ArrayList(File) {
    try this.readDirs(io);
    var files = ArrayList(File).init(this.allocator);

    var gen_index_html = try this.genIndexHtml(io);
    defer gen_index_html.deinit(this.allocator);
    try files.append(.{
        .path = "index.html",
        .data = gen_index_html.items,
    });
    return files;
}

pub fn deinit(self: *State) void {
    if (self.walker != null) {
        self.walker.?.deinit();
    }
    self.old_files.deinit();
    self.new_files.deinit();
}

test "Test generating html from markdown" {
    // const t = std.testing;
    // var talloc = t.allocator_instance;
    // defer {
    //     if (talloc.deinit() != 0) {
    //         @panic("Memory leaked");
    //     }
    // }

    // var state = try State.init(
    //     talloc.allocator(),
    //     try Io.Dir.cwd().openDir(
    //         t.io,
    //         "testDir",
    //         .{ .iterate = true },
    //     ),
    // );
    // defer state.deinit();
    // const web = try state.generateWeb(t.io);
    // defer web.deinit();
    // try t.expectEqual(1, web.items.len);
}

fn genMinishTest(T: type) type {
    return struct {
        const minish = @import("minish");
        const gen = minish.gen;
        const TestFn = @This();
        const FuncParam = struct { T, std.mem.Allocator };
        const FuncType = *const fn (input: FuncParam) NullErr!void;

        generator: gen.Generator(FuncParam),
        func: FuncType,
        options: minish.Options,

        const NullErr = error{Null};

        fn call(self: *const TestFn, alloc: std.mem.Allocator) !void {
            try minish.check(alloc, self.generator, self.func, self.options);
        }

        fn init(comptime generator: gen.Generator(T), func: FuncType, options: minish.Options) TestFn {
            return .{
                .generator = gen.tuple2(T, std.mem.Allocator, generator, gen.constant(std.testing.allocator)),
                .func = func,
                .options = options,
            };
        }
    };
}

test "Test reading directories" {
    const minish = @import("minish");
    const gen = minish.gen;
    const comb = minish.combinators;
    const GenDirActions = genMinishTest([]DirAction);
    const t = std.testing;

    const DataStruct = struct {
        dir_action: u8,
        string: [:0]const u8,
    };

    const variable_actions: comptime_int = 115;

    const data_struct_gen = comptime gen.array(DataStruct, variable_actions, gen.structure(DataStruct, .{ .dir_action = gen.intRange(u8, @backingInt(DirAction.DeleteDir), @backingInt(DirAction.AppendFile)), .string = comb.map([]const u8, [:0]const u8, gen.string(.{ .max_len = 10, .min_len = 3, .charset = .alphanumeric }), struct {
        fn fun(v: []const u8) [:0]const u8 {
            return t.allocator.dupeSentinel(u8, v, 0) catch unreachable;
        }
    }.fun, struct {
        fn fun(_: std.mem.Allocator, v: [:0]const u8) void {
            t.allocator.free(v);
        }
    }.fun) }));
    const diraction_gen = comptime comb.map([variable_actions]DataStruct, []DirAction, data_struct_gen, struct {
        fn func(datas: [variable_actions]DataStruct) []DirAction {
            var result = t.allocator.alloc(DirAction, variable_actions) catch unreachable;
            for (datas, 0..) |data, i| {
                const act = std.enums.fromInt(std.meta.Tag(DirAction), data.dir_action).?;
                result.ptr[i] = r: switch (act) {
                    .DeleteDir => {
                        break :r DirAction{ .DeleteDir = 0 };
                    },
                    .DoNothing => {
                        break :r DirAction{ .DoNothing = false };
                    },
                    .CreateDir => {
                        break :r DirAction{ .CreateDir = data.string };
                    },
                    .CreateFile => {
                        break :r DirAction{ .CreateFile = data.string };
                    },
                    .AppendFile => {
                        break :r DirAction{ .AppendFile = data.string };
                    },
                };
            }
            return result;
        }
    }.func, struct {
        fn func(_: std.mem.Allocator, v: []DirAction) void {
            t.allocator.free(v);
        }
    }.func);

    var talloc = t.allocator_instance;
    defer {
        if (talloc.deinit() != 0) {
            @panic("Memory leaked");
        }
        std.debug.print("DONE", .{});
    }

    const testrun = GenDirActions.init(diraction_gen, struct {
        fn call(val: struct { []DirAction, std.mem.Allocator }) GenDirActions.NullErr!void {
            var dir = t.tmpDir(.{ .iterate = true, .access_sub_paths = true });
            defer dir.cleanup();
            var state = State.init(
                val[1],
                dir.dir,
            ) catch unreachable;
            defer state.deinit();

            const old_len = state.new_files.items.len;
            var read_dirs_fut = t.io.concurrent(State.readDirs, .{&state,t.io}) catch unreachable;
            defer read_dirs_fut.cancel(t.io) catch {};
            var perform_actions_fut = t.io.concurrent(struct{
                fn fun(actions: [] const DirAction, io: Io) !void{
                    for(actions)|*action|{
                        try action.do(io);
                        try io.sleep(.fromMicroseconds(30), .awake);
                    }
                }
            }.fun, .{val.@"0", t.io}) catch unreachable;
            defer perform_actions_fut.cancel(t.io) catch unreachable;

            perform_actions_fut.await(t.io) catch {};

            const new_len = state.new_files.items.len;
            std.debug.print("val: {} > {}\n", .{ new_len, old_len });
            t.expect(new_len > old_len) catch unreachable;
            std.debug.print("Done baby!", .{});
        }
    }.call, .{
        .num_runs = 1,
    });
    try testrun.call(talloc.allocator());
}
