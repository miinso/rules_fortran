# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Unit tests for action validation (compiler flags, includes, defines)."""

load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo", "util")
load("//fortran:defs.bzl", "FortranInfo", "fortran_library")

# includes resolve against the package, full path like rules_cc (see #13)
_PACKAGE = "test/unit/action_validation"

# shared by two scenarios each
_LIB_WITH_INCLUDES = "action_validation_lib_with_includes"
_LIB_WITH_GENERATED_HDR = "action_validation_lib_with_generated_hdr"

def _fixtures():
    util.helper_target(
        fortran_library,
        name = _LIB_WITH_INCLUDES,
        srcs = ["simple_regular.f90"],
        includes = ["include"],
    )
    util.helper_target(
        native.genrule,
        name = "action_validation_generated_params",
        outs = ["gen/params.h"],
        cmd = "echo '  integer, parameter :: generated_n = 3' > $@",
    )
    util.helper_target(
        fortran_library,
        name = _LIB_WITH_GENERATED_HDR,
        srcs = ["uses_generated.f90"],
        hdrs = [":gen/params.h"],
        includes = ["gen"],
    )

# ----- helpers -----

def _compile(env, target):
    # fails unless the target has exactly one compile action
    return env.expect.that_target(target).action_named("FortranCompile")

def _include_flags_ending_with(env, target, suffix):
    return _compile(env, target).argv().transform(
        "-I flags ending with " + suffix,
        filter = lambda arg: arg.startswith("-I") and arg.endswith(suffix),
    )

def _argv_of_compile_of(env, target, src):
    """Subject for the argv of the one compile action that takes `src`."""
    argvs = [
        action.argv
        for action in target[TestingAspectInfo].actions
        if action.mnemonic == "FortranCompile" and _PACKAGE + "/" + src in action.argv
    ]
    env.expect.that_collection(argvs, expr = "compile actions of " + src).has_size(1)
    return env.expect.that_collection(
        argvs[0] if argvs else [],
        expr = "argv of the compile of " + src,
    )

# ----- scenarios -----

# Scenario: copts reach the compiler
# Given a library with two copts
# When Bazel analyzes the library
# Then the compile action carries both copts
def _test_copts_reach_compile_action(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["simple_regular.f90"],
        copts = ["-O3", "-march=native"],
    )
    analysis_test(name = name, impl = _test_copts_reach_compile_action_impl, target = name + "_lib")

def _test_copts_reach_compile_action_impl(env, target):
    _compile(env, target).argv().contains_at_least(["-O3", "-march=native"])

# Scenario: defines become -D flags on a preprocessed source
# Given a library with a .F90 source and two defines
# When Bazel analyzes the library
# Then the compile action carries one -D flag for each define
def _test_defines_become_d_flags(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["simple.F90"],
        defines = ["USE_MPI", "_OPENMP"],
    )
    analysis_test(name = name, impl = _test_defines_become_d_flags_impl, target = name + "_lib")

def _test_defines_become_d_flags_impl(env, target):
    _compile(env, target).argv().contains_at_least(["-DUSE_MPI", "-D_OPENMP"])

# Scenario: an include dir resolves against the library's package
# Given a library with includes that name a dir of its package
# When Bazel analyzes the library
# Then the compile action carries -I with the dir's path from the workspace root
def _test_includes_resolve_against_package(name):
    analysis_test(name = name, impl = _test_includes_resolve_against_package_impl, target = _LIB_WITH_INCLUDES)

def _test_includes_resolve_against_package_impl(env, target):
    _compile(env, target).argv().contains("-I" + _PACKAGE + "/include")

# Scenario: includes without a generated header add no output dir
# Given a library with includes and no generated header
# When Bazel analyzes the library
# Then the compile action carries -I for the source dir and no twin in the output tree
def _test_includes_without_generated_hdr_add_no_output_dir(name):
    analysis_test(
        name = name,
        impl = _test_includes_without_generated_hdr_add_no_output_dir_impl,
        target = _LIB_WITH_INCLUDES,
    )

def _test_includes_without_generated_hdr_add_no_output_dir_impl(env, target):
    # the twin would not exist on disk, and compilers warn about such a dir
    _include_flags_ending_with(env, target, "/include").contains_exactly(
        ["-I" + _PACKAGE + "/include"],
    )

# Scenario: a generated header adds the include dir's twin in the output tree
# Given a genrule that writes a header into the gen dir
# And a library that lists the header in hdrs and names the gen dir in includes
# When Bazel analyzes the library
# Then the compile action carries -I for gen in the source tree
# And the next -I for gen points into the output tree
def _test_generated_hdr_adds_output_include_dir(name):
    analysis_test(
        name = name,
        impl = _test_generated_hdr_adds_output_include_dir_impl,
        target = _LIB_WITH_GENERATED_HDR,
    )

def _test_generated_hdr_adds_output_include_dir_impl(env, target):
    _include_flags_ending_with(env, target, _PACKAGE + "/gen").contains_exactly([
        "-I" + _PACKAGE + "/gen",
        "-I" + target[TestingAspectInfo].bin_path + "/" + _PACKAGE + "/gen",
    ]).in_order()

# Scenario: a source includes a generated header by name
# Given a genrule that writes a header into the gen dir
# And a library that lists the header in hdrs and names the gen dir in includes
# And a source of the library with an INCLUDE line for the header
# When Bazel builds the library
# Then the compiler finds the header and the build succeeds
def _test_library_with_generated_hdr_builds(name):
    build_test(name = name, targets = [_LIB_WITH_GENERATED_HDR])

# Scenario: a source sees the modules of a dependency
# Given a library that defines a module
# And a second library that depends on it
# When Bazel analyzes the second library
# Then its compile action searches the module dir that the first library provides
def _test_dep_module_dir_is_searched(name):
    util.helper_target(
        fortran_library,
        name = name + "_dep",
        srcs = ["module_a.f90"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["module_b.f90"],
        deps = [name + "_dep"],
    )
    analysis_test(
        name = name,
        impl = _test_dep_module_dir_is_searched_impl,
        targets = {"dep": name + "_dep", "lib": name + "_lib"},
    )

def _test_dep_module_dir_is_searched_impl(env, targets):
    module_dirs = [d.path for d in targets.dep[FortranInfo].transitive_modules.to_list()]
    env.expect.that_collection(module_dirs, expr = "module dirs of the dep").has_size(1)
    _compile(env, targets.lib).argv().contains_at_least(["-I" + d for d in module_dirs])

# Scenario: an include dir that climbs out of the package fails
# Given a library with includes that name ".."
# When Bazel analyzes the library
# Then analysis fails with a message that rejects ".."
def _test_includes_with_dotdot_fail(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["simple_regular.f90"],
        includes = [".."],
    )
    analysis_test(
        name = name,
        impl = _test_includes_with_dotdot_fail_impl,
        target = name + "_lib",
        expect_failure = True,
    )

# "." fails only in the root package (it resolves to the workspace root),
# so there is no scenario for it here (see #16)
def _test_includes_with_dotdot_fail_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.str_matches("*includes cannot contain '..'*"),
    )

# Scenario: defines fail on a library with no preprocessed source
# Given a library with a define and only a .f90 source
# When Bazel analyzes the library
# Then analysis fails with a message that asks for an uppercase extension
def _test_defines_without_preprocessed_source_fail(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["simple_regular.f90"],
        defines = ["USE_MPI"],
    )
    analysis_test(
        name = name,
        impl = _test_defines_without_preprocessed_source_fail_impl,
        target = name + "_lib",
        expect_failure = True,
    )

# see #14
def _test_defines_without_preprocessed_source_fail_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.str_matches("*uppercase extension*"),
    )

# Scenario: defines reach only the preprocessed sources of a mixed library
# Given a library with a define, one .F90 source and one .f90 source
# When Bazel analyzes the library
# Then the library has one compile action for each source
# And the compile of the .F90 source carries the define
# And the compile of the .f90 source does not carry it
def _test_defines_reach_preprocessed_sources_only(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["simple.F90", "simple_regular.f90"],
        defines = ["USE_MPI"],
    )
    analysis_test(
        name = name,
        impl = _test_defines_reach_preprocessed_sources_only_impl,
        target = name + "_lib",
    )

def _test_defines_reach_preprocessed_sources_only_impl(env, target):
    compiles = [a for a in target[TestingAspectInfo].actions if a.mnemonic == "FortranCompile"]
    env.expect.that_collection(compiles, expr = "compile actions").has_size(2)
    _argv_of_compile_of(env, target, "simple.F90").contains("-DUSE_MPI")
    _argv_of_compile_of(env, target, "simple_regular.f90").not_contains("-DUSE_MPI")

# Scenario: an .inc file in hdrs reaches the compile action
# Given a library with an .inc file in hdrs
# When Bazel analyzes the library
# Then the compile action takes the .inc file as an input
def _test_inc_hdr_is_compile_input(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["simple_regular.f90"],
        hdrs = ["test.inc"],
    )
    analysis_test(name = name, impl = _test_inc_hdr_is_compile_input_impl, target = name + "_lib")

# see #17
def _test_inc_hdr_is_compile_input_impl(env, target):
    _compile(env, target).inputs().contains_predicate(matching.file_basename_equals("test.inc"))

# Scenario: a prebuilt .mod file in hdrs reaches the compile action
# Given a library with a .mod file in hdrs
# When Bazel analyzes the library
# Then the compile action takes the .mod file as an input
def _test_mod_hdr_is_compile_input(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["simple_regular.f90"],
        hdrs = ["test.mod"],
    )
    analysis_test(name = name, impl = _test_mod_hdr_is_compile_input_impl, target = name + "_lib")

def _test_mod_hdr_is_compile_input_impl(env, target):
    _compile(env, target).inputs().contains_predicate(matching.file_basename_equals("test.mod"))

# Scenario: the compiler preprocesses a .F90 source once more, for the module order
# Given a library with a define, a copt, an include dir, a dep, one .F90 source and one .f90 source
# When Bazel analyzes the library
# Then the library has one preprocess action, on the .F90 source
# And that action runs the compiler with -E and without -c
# And every other flag of that action is a flag of the compile of the same source
# And that action lacks only the module dirs and the output of that compile
# And the action that orders the modules takes the output of that action
def _test_preprocessed_source_is_preprocessed_for_the_order(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["simple.F90", "simple_regular.f90"],
        copts = ["-O1"],
        defines = ["USE_MPI"],
        includes = ["include"],
        deps = [_LIB_WITH_INCLUDES],
    )
    analysis_test(
        name = name,
        impl = _test_preprocessed_source_is_preprocessed_for_the_order_impl,
        target = name + "_lib",
    )

def _is_module_dir_flag(arg):
    # -I<target>_module_pass/modules or -I<dep>_modules/<source>
    return arg.startswith("-I") and (arg.endswith("_module_pass/modules") or "_modules/" in arg)

def _test_preprocessed_source_is_preprocessed_for_the_order_impl(env, target):
    actions = target[TestingAspectInfo].actions
    preprocesses = [a for a in actions if a.mnemonic == "FortranPreprocess"]
    env.expect.that_collection(preprocesses, expr = "preprocess actions").has_size(1)
    if not preprocesses:
        return
    argv = preprocesses[0].argv
    text = preprocesses[0].outputs.to_list()[0]
    env.expect.that_collection(argv, expr = "argv of the preprocess").contains_at_least([
        "-E",
        "-O1",
        "-DUSE_MPI",
        _PACKAGE + "/simple.F90",
    ])
    env.expect.that_collection(argv, expr = "argv of the preprocess").not_contains("-c")

    compile_argv = [
        a.argv
        for a in actions
        if a.mnemonic == "FortranCompile" and _PACKAGE + "/simple.F90" in a.argv
    ][0]
    own = ["-E", "-o", text.path]
    env.expect.that_collection(
        [arg for arg in argv[1:] if arg not in own and arg not in compile_argv],
        expr = "flags of the preprocess that the compile lacks",
    ).has_size(0)
    env.expect.that_collection(
        [
            arg
            for arg in compile_argv[1:]
            if arg not in argv and arg != "-c" and not arg.endswith(".o") and
               not arg.startswith("-J") and not _is_module_dir_flag(arg)
        ],
        expr = "flags of the compile that the preprocess lacks",
    ).has_size(0)
    env.expect.that_collection(
        [arg for arg in argv if _is_module_dir_flag(arg)],
        expr = "module dirs that the preprocess would wait for",
    ).has_size(0)
    env.expect.that_collection(
        [f.path for f in preprocesses[0].inputs.to_list() if f.is_directory],
        expr = "module dirs in the inputs of the preprocess",
    ).has_size(0)

    orders = [a for a in actions if a.mnemonic == "FortranModuleOrder"]
    env.expect.that_collection(orders, expr = "order actions").has_size(1)
    env.expect.that_collection(
        [f.path for f in orders[0].inputs.to_list()],
        expr = "inputs of the order action",
    ).contains(text.path)

# Scenario: -cpp in copts puts every source through the preprocess action
# Given a library with copts = ["-cpp"] and two .f90 sources
# When Bazel analyzes the library
# Then the library has one preprocess action per source
def _test_cpp_copt_preprocesses_every_source_for_the_order(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["module_a.f90", "module_b.f90"],
        copts = ["-cpp"],
    )
    analysis_test(
        name = name,
        impl = _test_cpp_copt_preprocesses_every_source_for_the_order_impl,
        target = name + "_lib",
    )

def _test_cpp_copt_preprocesses_every_source_for_the_order_impl(env, target):
    env.expect.that_collection(
        [a for a in target[TestingAspectInfo].actions if a.mnemonic == "FortranPreprocess"],
        expr = "preprocess actions",
    ).has_size(2)

# Scenario: -P in copts does not reach the preprocess action
# Given a library with one .F90 source and one .f90 source, and -P in copts in each way that the compiler takes it
# And other flags for the preprocessor next to it
# When Bazel analyzes the library
# Then the compile of the .F90 source has the copts as they are
# And its preprocess action has the other flags and no -P, which leaves out the line markers that the scanner reads
_P_COPTS = [
    "-P",
    "-Wp,-P",
    "-Wp,-DONE,-P,-DTWO",
    "-Xpreprocessor",
    "-DTHREE",
    "-Xpreprocessor",
    "-P",
    "-O1",
]

def _test_preprocess_action_keeps_line_markers(name):
    util.helper_target(
        fortran_library,
        name = name + "_lib",
        srcs = ["simple.F90", "simple_regular.f90"],
        copts = _P_COPTS,
    )
    analysis_test(
        name = name,
        impl = _test_preprocess_action_keeps_line_markers_impl,
        target = name + "_lib",
    )

def _test_preprocess_action_keeps_line_markers_impl(env, target):
    _argv_of_compile_of(env, target, "simple.F90").contains_at_least(_P_COPTS).in_order()
    preprocess = [a for a in target[TestingAspectInfo].actions if a.mnemonic == "FortranPreprocess"][0]
    env.expect.that_collection(
        [arg for arg in preprocess.argv if "-P" in arg.split(",")],
        expr = "args of the preprocess with -P",
    ).has_size(0)
    copts = ["-Wp,-DONE,-DTWO", "-Xpreprocessor", "-DTHREE", "-O1"]
    env.expect.that_collection(
        [arg for arg in preprocess.argv if arg in copts],
        expr = "copts of the preprocess",
    ).contains_exactly(copts).in_order()

# Scenario: a library with nothing to preprocess, or with one source, gets no preprocess action
# Given a library of two .f90 sources, and a library of one .F90 source
# When Bazel analyzes each
# Then neither has a preprocess action
def _test_no_preprocess_action_without_need(name):
    util.helper_target(
        fortran_library,
        name = name + "_plain_lib",
        srcs = ["module_a.f90", "module_b.f90"],
    )
    util.helper_target(
        fortran_library,
        name = name + "_single_lib",
        srcs = ["simple.F90"],
    )
    analysis_test(
        name = name,
        impl = _test_no_preprocess_action_without_need_impl,
        targets = {
            "plain": name + "_plain_lib",
            "single": name + "_single_lib",
        },
    )

def _test_no_preprocess_action_without_need_impl(env, targets):
    for target in [targets.plain, targets.single]:
        env.expect.that_collection(
            [a for a in target[TestingAspectInfo].actions if a.mnemonic == "FortranPreprocess"],
            expr = "preprocess actions of " + str(target.label),
        ).has_size(0)

def action_validation_test_suite(name):
    """Test suite for action validation."""
    _fixtures()
    test_suite(
        name = name,
        tests = [
            _test_copts_reach_compile_action,
            _test_defines_become_d_flags,
            _test_includes_resolve_against_package,
            _test_includes_without_generated_hdr_add_no_output_dir,
            _test_generated_hdr_adds_output_include_dir,
            _test_library_with_generated_hdr_builds,
            _test_dep_module_dir_is_searched,
            _test_includes_with_dotdot_fail,
            _test_defines_without_preprocessed_source_fail,
            _test_defines_reach_preprocessed_sources_only,
            _test_preprocessed_source_is_preprocessed_for_the_order,
            _test_cpp_copt_preprocesses_every_source_for_the_order,
            _test_preprocess_action_keeps_line_markers,
            _test_no_preprocess_action_without_need,
            _test_inc_hdr_is_compile_input,
            _test_mod_hdr_is_compile_input,
        ],
    )
