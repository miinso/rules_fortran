"""Unit tests for the MSVC C runtime that Fortran follows on Windows."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:unit_test.bzl", "unit_test")
load("@rules_testing//lib:util.bzl", "util")
load("//fortran:defs.bzl", "fortran_binary", "fortran_library")
load("//fortran:toolchain.bzl", "fortran_toolchain")
load("//fortran/private:msvc.bzl", "msvc_runtime")

_PACKAGE = "//test/unit/msvc"

_WINDOWS_ONLY = ["@platforms//os:windows"]

# each scenario names its own c runtime, whatever the test run's command line says
_DLL_CRT = {
    "//command_line_option:compilation_mode": "fastbuild",
    "//command_line_option:features": [],
}
_STATIC_CRT = {
    "//command_line_option:compilation_mode": "fastbuild",
    "//command_line_option:features": ["static_link_msvcrt"],
}
_DLL_DEBUG_CRT = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:features": [],
}

# shared by the scenarios: a binary with one source, and c++ that links fortran
_HELLO = "hello"
_CPP = "cpp_links_fortran"

def _fixtures():
    util.helper_target(
        fortran_binary,
        name = _HELLO,
        srcs = ["hello.f90"],
    )
    util.helper_target(
        fortran_library,
        name = "greet",
        srcs = ["greet.f90"],
    )
    util.helper_target(
        cc_binary,
        name = _CPP,
        srcs = ["main.cc"],
        deps = ["greet"],
    )

def _toolchain(name, **kwargs):
    """registers nothing: the test names it in extra_toolchains."""
    util.helper_target(
        fortran_toolchain,
        name = name + "_toolchain_impl",
        archiver = "fake_tool.sh",
        compiler = "fake_tool.sh",
        linker = "fake_tool.sh",
        **kwargs
    )
    util.helper_target(
        native.toolchain,
        name = name + "_toolchain",
        toolchain = name + "_toolchain_impl",
        toolchain_type = "//fortran:toolchain_type",
    )
    return _DLL_CRT | {"//command_line_option:extra_toolchains": ["{}:{}_toolchain".format(_PACKAGE, name)]}

# ----- then-steps -----

def _is_fortran_runtime(arg):
    name = arg.replace("\\", "/").rsplit("/", 1)[-1].lower()
    return name.endswith(".lib") and ("runtime." in name or "decimal." in name)

def _expect_runtime(env, target, flag, library, mnemonics = ["FortranCompile", "FortranLink"]):
    for mnemonic in mnemonics:
        argv = env.expect.that_target(target).action_named(mnemonic).argv()
        if flag:
            argv.contains("-fms-runtime-lib=" + flag)
        else:
            argv.not_contains_predicate(matching.contains("-fms-runtime-lib"))

    # every fortran runtime on the link line is the expected build: another one
    # would bring a second c runtime. llvm 20 splits it in two (runtime and decimal)
    runtimes = env.expect.that_target(target).action_named(mnemonics[-1]).argv().transform(
        desc = "fortran runtime libraries",
        filter = _is_fortran_runtime,
    )
    runtimes.contains_predicate(matching.str_endswith(library))
    runtimes.not_contains_predicate(matching.custom(
        "a fortran runtime other than *" + library,
        lambda arg: not arg.endswith(library),
    ))

def _follows_dll_runtime(env, target):
    _expect_runtime(env, target, "dll", ".dynamic.lib")

def _follows_static_runtime(env, target):
    _expect_runtime(env, target, "static", ".static.lib")

def _follows_dll_debug_runtime(env, target):
    _expect_runtime(env, target, "dll_dbg", ".dynamic_dbg.lib")

def _cpp_link_takes_dll_runtime(env, target):
    _expect_runtime(env, target, None, ".dynamic.lib", mnemonics = ["CppLink"])

def _cpp_link_takes_static_runtime(env, target):
    _expect_runtime(env, target, None, ".static.lib", mnemonics = ["CppLink"])

def _no_runtime_flag(env, target):
    for mnemonic in ["FortranCompile", "FortranLink"]:
        env.expect.that_target(target).action_named(mnemonic).argv().not_contains_predicate(
            matching.contains("-fms-runtime-lib"),
        )

def _static_library_without_flag(env, target):
    _expect_runtime(env, target, None, "only_static.runtime.lib")

def _expect_runtimes(env, cases):
    for argv, expected in cases:
        env.expect.that_collection(
            [msvc_runtime(argv)],
            expr = "msvc_runtime({})".format(argv),
        ).contains_exactly([expected])

def _crt_flag_names_runtime(env):
    _expect_runtimes(env, [
        (["cl.exe", "/nologo", "/MD", "/c"], "dll"),
        (["/MDd"], "dll_dbg"),
        (["/MT"], "static"),
        (["/MTd"], "static_dbg"),
        (["-MD"], "dll"),
        (["-MTd"], "static_dbg"),
    ])

def _last_crt_flag_wins(env):
    _expect_runtimes(env, [
        (["/MD", "/O2", "/MT"], "static"),
        (["/MTd", "/MD"], "dll"),
    ])

def _no_crt_flag_gives_none(env):
    _expect_runtimes(env, [
        (["cl.exe", "/O2", "/DMD", "/MDX", "MD", "/md"], None),
        (["/MP", "/Fofoo/MD.obj"], None),
        ([], None),
    ])

# ----- scenarios -----

# Scenario: fortran follows the dll c runtime
# Given a fortran binary
# And a cc toolchain that compiles with /MD, the default
# When Bazel analyzes the binary for windows
# Then the compile and the link carry -fms-runtime-lib=dll
# And the link takes the fortran runtime built for the dll c runtime, and no other
def _test_fortran_follows_dll_runtime(name):
    analysis_test(
        name = name,
        impl = _follows_dll_runtime,
        target = _HELLO,
        config_settings = _DLL_CRT,
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: fortran follows the static c runtime
# Given a fortran binary
# And --features=static_link_msvcrt on the command line
# When Bazel analyzes the binary for windows
# Then the compile and the link carry -fms-runtime-lib=static
# And the link takes the fortran runtime built for the static c runtime, and no other
def _test_fortran_follows_static_runtime(name):
    analysis_test(
        name = name,
        impl = _follows_static_runtime,
        target = _HELLO,
        config_settings = _STATIC_CRT,
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: fortran follows the debug c runtime
# Given a fortran binary
# And -c dbg on the command line
# When Bazel analyzes the binary for windows
# Then the compile and the link carry -fms-runtime-lib=dll_dbg
# And the link takes the fortran runtime built for the debug dll c runtime, and no other
def _test_fortran_follows_debug_runtime(name):
    analysis_test(
        name = name,
        impl = _follows_dll_debug_runtime,
        target = _HELLO,
        config_settings = _DLL_DEBUG_CRT,
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: a c++ link takes the fortran runtime of its c runtime
# Given a cc_binary that depends on a fortran library
# And a cc toolchain that compiles with /MD, the default
# When Bazel analyzes the cc_binary for windows
# Then its link takes the fortran runtime built for the dll c runtime, and no other
def _test_cpp_link_takes_dll_runtime(name):
    analysis_test(
        name = name,
        impl = _cpp_link_takes_dll_runtime,
        target = _CPP,
        config_settings = _DLL_CRT,
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: a static c++ link takes the static fortran runtime
# Given a cc_binary that depends on a fortran library
# And --features=static_link_msvcrt on the command line
# When Bazel analyzes the cc_binary for windows
# Then its link takes the fortran runtime built for the static c runtime, and no other
def _test_cpp_link_takes_static_runtime(name):
    analysis_test(
        name = name,
        impl = _cpp_link_takes_static_runtime,
        target = _CPP,
        config_settings = _STATIC_CRT,
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: a toolchain without runtime libraries keeps the compiler's default
# Given a toolchain that lists no msvc_runtime_libraries
# When Bazel analyzes a binary for windows under that toolchain
# Then the compile and the link carry no -fms-runtime-lib flag
def _test_toolchain_without_libraries_adds_no_flag(name):
    analysis_test(
        name = name,
        impl = _no_runtime_flag,
        target = _HELLO,
        config_settings = _toolchain(name),
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: a toolchain with only a static runtime keeps it
# Given a toolchain that lists a fortran runtime for the static c runtime only
# And a cc toolchain that compiles with /MD, the default
# When Bazel analyzes a binary for windows under that toolchain
# Then the compile and the link carry no -fms-runtime-lib flag
# And the link takes the static fortran runtime
def _test_static_only_toolchain_keeps_static(name):
    analysis_test(
        name = name,
        impl = _static_library_without_flag,
        target = _HELLO,
        config_settings = _toolchain(
            name,
            msvc_runtime_libraries = {"only_static.runtime.lib": "static"},
        ),
        attr_values = {"target_compatible_with": _WINDOWS_ONLY},
    )

# Scenario: a c runtime flag names the runtime
# Given a cc command line with /MD, /MDd, /MT or /MTd, or the same after a dash
# When msvc_runtime reads the command line
# Then it returns dll, dll_dbg, static or static_dbg
def _test_crt_flag_names_runtime(name):
    unit_test(name = name, impl = _crt_flag_names_runtime)

# Scenario: the last c runtime flag wins
# Given a cc command line with two different c runtime flags
# When msvc_runtime reads the command line
# Then it returns the runtime of the flag that comes last
def _test_last_crt_flag_wins(name):
    unit_test(name = name, impl = _last_crt_flag_wins)

# Scenario: a cc command line without a c runtime flag gives none
# Given a cc command line whose flags only look like a c runtime flag
# When msvc_runtime reads the command line
# Then it returns None
def _test_no_crt_flag_gives_none(name):
    unit_test(name = name, impl = _no_crt_flag_gives_none)

def msvc_test_suite(name):
    """Test suite for the MSVC C runtime that Fortran follows.

    Args:
      name: name of the test suite.
    """
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_fortran_follows_dll_runtime,
            _test_fortran_follows_static_runtime,
            _test_fortran_follows_debug_runtime,
            _test_cpp_link_takes_dll_runtime,
            _test_cpp_link_takes_static_runtime,
            _test_toolchain_without_libraries_adds_no_flag,
            _test_static_only_toolchain_keeps_static,
            _test_crt_flag_names_runtime,
            _test_last_crt_flag_wins,
            _test_no_crt_flag_gives_none,
        ],
    )
