const std = @import("std");
const std_build = std.Build;
const Build = std.Build;
const CompileStep = Build.Step.Compile;
const zt = @import("zt");
pub const CrossTarget = std.zig.CrossTarget;
pub const OptimizeMode = std.builtin.OptimizeMode;

const anon_modules = .{
    // .{ .name = "tmp_file", .path = "./tmp/feed_urls.txt" },
    .{ .name = "tmp_file", .path = "./tmp/lobste.rs" },
    // .{ .name = "tmp_file", .path = "./test/atom.atom" },
    .{ .name = "atom.atom", .path = "./test/atom.atom" },
    .{ .name = "atom.xml", .path = "./test/atom.xml" },
    .{ .name = "rss2.xml", .path = "./test/rss2.xml" },
    .{ .name = "json_feed.json", .path = "./test/json_feed.json" },
    .{ .name = "many-links.html", .path = "./test/many-links.html" },
};

pub fn build(b: *Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const source_file: []const u8 = "src/main.zig";

    const opts_exe: Build.ExecutableOptions = .{
        .name = "feedgaze",
        .root_module = b.createModule(.{ // this line was added
            .root_source_file = b.path(source_file),
            .target = target,
            .optimize = optimize,
        }),
        // TODO: currently this will fail in debug build which uses zig's own
        // backend. Just fails no specific error message.
        // Have to enable 'use_llvm' to compile in debug mode
        // .use_llvm = true,
        // .use_lld = true,
    };

    if (optimize != .debug) {
        const esbuild = b.findProgram(.{.names = &.{"esbuild"}}) orelse
            @panic("Could not find command 'esbuild'");
        const command_minify = b.addSystemCommand(&.{
            esbuild,
            "--allow-overwrite",
            "--log-level=error",
            "--bundle",
            "--minify",
            "src/server/main.css",
            "src/server/main.js",
            "src/server/relative-time.js",
            "--outdir=src/server/dist"
        });
        b.getInstallStep().dependOn(&command_minify.step);

        if (b.findProgram(.{.names = &.{"purgecss"}})) |purgecss| {
            const command_purgecss = b.addSystemCommand(&.{
                purgecss,
                "--config",
                "./purgecss-cli.config.js"
            });
            command_purgecss.step.dependOn(&command_minify.step);
            // b.getInstallStep().dependOn(&command_purgecss.step);
        } else {
            std.log.warn("Missing command 'purgecss'. Can't remove unused CSS", .{});
        }
    }
    
    const exe = b.addExecutable(opts_exe);
    commonModules(b, exe, .{ .target = target, .optimize = optimize });

    b.installArtifact(exe);

    const exe_check = b.addExecutable(opts_exe);
    commonModules(b, exe_check, .{ .target = target, .optimize = optimize });

    const check = b.step("check", "Check if app compiles");
    check.dependOn(&exe_check.step);

    const run_cmd = b.addRunArtifact(exe);
    // TODO: Need to see if this works the way I think
    run_cmd.addPassthruArgs();

    const tmp_file = anon_modules[0];
    exe.root_module.addAnonymousImport(tmp_file.name, .{
        .root_source_file = b.path(tmp_file.path),
    });

    run_cmd.step.dependOn(b.getInstallStep());

    // This creates a build step. It will be visible in the `zig build --help` menu,
    // and can be selected like this: `zig build run`
    // This will evaluate the `run` step rather than the default, which is "install".
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    // Creates a step for unit testing.
    const test_source: []const u8 = source_file;
    var test_cmd = b.addTest(.{
        .root_module = b.createModule(.{ // this line was added
            .root_source_file = b.path(test_source),
            .target = target,
            .optimize = optimize,
        }),
        // .use_llvm = true,
        // .use_lld = false,
    });

    inline for (anon_modules) |file| {
        test_cmd.root_module.addAnonymousImport(file.name, .{
            .root_source_file = b.path(file.path),
        });
    }

    commonModules(b, test_cmd, .{ .target = target, .optimize = optimize });

    const run_unit_tests = b.addRunArtifact(test_cmd);
    const test_step = b.step("test", "Run file tests");
    test_step.dependOn(&run_unit_tests.step);


    const opts_ico: Build.ExecutableOptions = .{
        .name = "image",
        .root_module = b.createModule(.{ // this line was added
            .root_source_file = b.path("src/image.zig"),
            .target = target,
            .optimize = optimize,
        }),
    };

    const exe_ico = b.addExecutable(opts_ico);
    b.installArtifact(exe);
    const ico_cmd = b.addRunArtifact(exe_ico);

    const ico_step = b.step("image", "run image");
    ico_step.dependOn(&ico_cmd.step);
}

fn commonModules(b: *Build, step: *CompileStep, dep_args: anytype) void {
    const sqlite_dep = b.dependency("sqlite", dep_args);
    step.root_module.addImport("sqlite", sqlite_dep.module("sqlite"));

    const args = b.dependency("args", dep_args);
    step.root_module.addImport("zig-args", args.module("args"));

    const zdt = b.dependency("zdt", dep_args);
    step.root_module.addImport("zdt", zdt.module("zdt"));

    const known_folders = b.dependency("known_folders", dep_args);
    step.root_module.addImport("known-folders", known_folders.module("known-folders"));

    const superhtml = b.dependency("superhtml", dep_args);
    step.root_module.addImport("superhtml", superhtml.module("superhtml"));

    const html = b.dependency("html", dep_args);
    step.root_module.addImport("html", html.module("html"));

    // NOTE: avoid this bug: 'https://codeberg.org/ziglang/zig/issues/31613'
    // conflicts with 'html' (zhtml) dependency
    const zxml_opts = .{
        .intlen = "u64",
        .target = dep_args.target,
        .optimize = dep_args.optimize,
    };
    const zxml = b.dependency("zxml", zxml_opts);
    step.root_module.addImport("zxml", zxml.module("zxml"));

    const zignal = b.dependency("zignal", dep_args);
    step.root_module.addImport("zignal", zignal.module("zignal"));

    const zt_dep = b.dependency("zt", dep_args);
    step.root_module.addImport("zt", zt_dep.module("zt"));

    const dusty_dep = b.dependency("dusty", .{
        .target = dep_args.target,
        .optimize = dep_args.optimize,
        .compression = true,
    });
    step.root_module.addImport("dusty", dusty_dep.module("dusty"));

    const templates = zt.addTemplates(b, zt_dep, &.{
        b.path("src/templates/pages.zt"),
    });

    step.step.dependOn(templates);

    step.root_module.addImport("build_zig_zon", b.createModule(.{
        .root_source_file = b.path("build.zig.zon"),
        .target = dep_args.target,
        .optimize = dep_args.optimize,
    }));



}
