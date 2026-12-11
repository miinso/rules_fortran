"""Unit tests for fortran_import."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "FortranInfo", "fortran_import", "fortran_library", "fortran_test")

_NOT_WINDOWS = select({
    "@platforms//os:windows": ["@platforms//:incompatible"],
    "//conditions:default": [],
})

def _prebuilt_impl(ctx):
    """Builds vendor.mod and libvendor.a the way an outside build would have left them."""
    toolchain = ctx.toolchains["//fortran:toolchain_type"].fortran
    src = ctx.file.src
    mod = ctx.actions.declare_file(ctx.label.name + "/vendor.mod")
    obj = ctx.actions.declare_file(ctx.label.name + "/vendor.o")
    lib = ctx.actions.declare_file(ctx.label.name + "/libvendor.a")

    ctx.actions.run(
        executable = toolchain.compiler,
        arguments = toolchain.compiler_flags + [
            toolchain.module_flag_format.format(mod.dirname),
            "-c",
            src.path,
            "-o",
            obj.path,
        ],
        inputs = depset([src], transitive = [toolchain.all_files]),
        outputs = [mod, obj],
        mnemonic = "TestPrebuiltCompile",
        toolchain = "//fortran:toolchain_type",
    )
    ctx.actions.run(
        executable = toolchain.archiver,
        arguments = ["rcs", lib.path, obj.path],
        inputs = [obj],
        outputs = [lib],
        mnemonic = "TestPrebuiltArchive",
        toolchain = "//fortran:toolchain_type",
    )
    return [
        DefaultInfo(files = depset([mod, lib])),
        OutputGroupInfo(mod = depset([mod]), lib = depset([lib])),
    ]

_prebuilt = rule(
    implementation = _prebuilt_impl,
    attrs = {"src": attr.label(allow_single_file = True)},
    toolchains = ["//fortran:toolchain_type"],
)

# the "outside" build. everything below takes only its two output files
_PREBUILT = "vendor_prebuilt"
_VENDOR_MOD = "vendor_mod"
_VENDOR_LIB = "vendor_lib"

# shared by most scenarios: an import with a .mod file and a static library
_VENDOR = "vendor"

# shared by two scenarios: a library whose module uses the imported module
_WRAPPER = "wrapper"

def _fixtures():
    util.helper_target(
        _prebuilt,
        name = _PREBUILT,
        src = "vendor.f90",
    )
    util.helper_target(
        native.filegroup,
        name = _VENDOR_MOD,
        srcs = [_PREBUILT],
        output_group = "mod",
    )
    util.helper_target(
        native.filegroup,
        name = _VENDOR_LIB,
        srcs = [_PREBUILT],
        output_group = "lib",
    )
    util.helper_target(
        fortran_import,
        name = _VENDOR,
        modules = [_VENDOR_MOD],
        static_library = _VENDOR_LIB,
    )
    util.helper_target(
        fortran_library,
        name = _WRAPPER,
        srcs = ["wrapper.f90"],
        deps = [_VENDOR],
    )

def _module_names(target):
    return [f.basename for f in target[FortranInfo].transitive_modules.to_list()]

def _libraries(target):
    return [
        library
        for linker_input in target[CcInfo].linking_context.linker_inputs.to_list()
        for library in linker_input.libraries
    ]

def _own_library(env, target):
    for linker_input in target[CcInfo].linking_context.linker_inputs.to_list():
        if linker_input.owner == target.label and linker_input.libraries:
            return linker_input.libraries[0]
    env.fail("expected {} to own a library in its CcInfo".format(target.label))
    return None

# Scenario: a program uses a prebuilt module and links its archive
# Given an import with a .mod file and a static library
# When Bazel builds and runs a test that uses the module
# Then the test compiles against the .mod file and calls into the archive
def _test_program_uses_imported_module(name):
    fortran_test(
        name = name,
        srcs = ["main.f90"],
        deps = [_VENDOR],
    )

# Scenario: imported modules reach dependents of dependents
# Given a library whose module uses an imported module
# And a test that depends on that library only
# When Bazel builds and runs the test
# Then the compiler finds the imported .mod file through the library
# And the linker links the imported archive
def _test_import_reaches_indirect_dependents(name):
    fortran_test(
        name = name,
        srcs = ["via_wrapper_main.f90"],
        deps = [_WRAPPER],
    )

# Scenario: an imported module and two sources in one target
# Given a test with two sources where one uses the module of the other
# And one of the two sources uses an imported module
# When Bazel builds and runs the test
# Then the module pass of the test finds the imported .mod file too
def _test_import_with_two_sources(name):
    fortran_test(
        name = name,
        srcs = [
            "via_wrapper_main.f90",
            "wrapper.f90",
        ],
        deps = [_VENDOR],
    )

# Scenario: an import hands its modules and its archive to dependents
# Given an import with a .mod file and a static library
# When a rule reads the import's providers
# Then FortranInfo holds the .mod file
# And CcInfo holds the archive without alwayslink
# And CcInfo holds the Fortran runtime next to the archive
def _test_import_provides_modules_and_archive(name):
    analysis_test(name = name, impl = _test_import_provides_modules_and_archive_impl, target = _VENDOR)

def _test_import_provides_modules_and_archive_impl(env, target):
    env.expect.that_collection(_module_names(target), expr = "FortranInfo modules").contains_exactly(["vendor.mod"])

    library = _own_library(env, target)
    if library:
        env.expect.that_str(library.static_library.basename).equals("libvendor.a")
        env.expect.that_bool(library.alwayslink, expr = "alwayslink of the archive").equals(False)

    # the archive holds Fortran code, so the runtime has to come along for cc_binary
    env.expect.that_int(len(_libraries(target)), expr = "number of libraries in CcInfo").is_greater_than(1)

# Scenario: a dependent searches the directory of an imported .mod file
# Given a library that depends on an import
# When Bazel analyzes the library
# Then the compile line names the directory of the .mod file exactly once
def _test_module_file_directory_is_on_compile_line(name):
    analysis_test(name = name, impl = _test_module_file_directory_is_on_compile_line_impl, target = _WRAPPER)

def _test_module_file_directory_is_on_compile_line_impl(env, target):
    env.expect.that_target(target).action_named("FortranCompile").argv().transform(
        "-I args for the directory of vendor.mod",
        filter = lambda arg: arg.startswith("-I") and arg.endswith("/" + _PREBUILT),
    ).has_size(1)

# Scenario: alwayslink on an import reaches CcInfo
# Given an import with alwayslink = True
# When a rule reads the import's CcInfo
# Then CcInfo marks the archive alwayslink
def _test_alwayslink_reaches_ccinfo(name):
    util.helper_target(
        fortran_import,
        name = name + "_vendor",
        alwayslink = True,
        modules = [_VENDOR_MOD],
        static_library = _VENDOR_LIB,
    )
    analysis_test(name = name, impl = _test_alwayslink_reaches_ccinfo_impl, target = name + "_vendor")

def _test_alwayslink_reaches_ccinfo_impl(env, target):
    library = _own_library(env, target)
    if library:
        env.expect.that_bool(library.alwayslink, expr = "alwayslink of the archive").equals(True)

# Scenario: an import with modules and no library
# Given an import with only .mod files
# When a rule reads the import's providers
# Then FortranInfo holds the .mod file
# And CcInfo has nothing to link
def _test_import_with_modules_only_links_nothing(name):
    util.helper_target(
        fortran_import,
        name = name + "_vendor",
        modules = [_VENDOR_MOD],
    )
    analysis_test(name = name, impl = _test_import_with_modules_only_links_nothing_impl, target = name + "_vendor")

def _test_import_with_modules_only_links_nothing_impl(env, target):
    env.expect.that_collection(_module_names(target), expr = "FortranInfo modules").contains_exactly(["vendor.mod"])

    # nothing to link, not even the runtime
    env.expect.that_collection(_libraries(target), expr = "libraries in CcInfo").has_size(0)

# Scenario: a test runs against an import that only has a shared library
# Given an import with a shared library and no static library
# When Bazel builds and runs a test that links the import
# Then the linker links the shared library
# And the test finds the shared library again when the test starts
def _test_imported_shared_library_runs(name):
    # a library that exists only in shared form
    shared = "lib" + name + "_vendor.so"

    # macos: the dylib has to carry an @rpath install name (bazel 7.x sets none)
    util.helper_target(
        cc_binary,
        name = shared,
        srcs = ["shared.c"],
        linkopts = select({
            "@platforms//os:macos": ["-Wl,-install_name,@rpath/" + shared],
            "//conditions:default": [],
        }),
        linkshared = True,
        target_compatible_with = _NOT_WINDOWS,
    )
    util.helper_target(
        fortran_import,
        name = name + "_vendor",
        shared_library = shared,
        target_compatible_with = _NOT_WINDOWS,
    )

    # not on windows: a dll cannot be linked without its import library
    fortran_test(
        name = name,
        srcs = ["shared_main.f90"],
        target_compatible_with = _NOT_WINDOWS,
        deps = [name + "_vendor"],
    )

def fortran_import_test_suite(name):
    """Test suite for fortran_import.

    Args:
      name: name of the test suite.
    """
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_program_uses_imported_module,
            _test_import_reaches_indirect_dependents,
            _test_import_with_two_sources,
            _test_import_provides_modules_and_archive,
            _test_module_file_directory_is_on_compile_line,
            _test_alwayslink_reaches_ccinfo,
            _test_import_with_modules_only_links_nothing,
            _test_imported_shared_library_runs,
        ],
    )
