# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""A test of the order that the module scanner gives the sources of a library.

That a library builds does not show that the scanner read every `use`: the module
pass tries a failed source again after the others. So these tests read the order
file that the build of the library writes.
"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_shell//shell:sh_test.bzl", "sh_test")

_ModuleOrderInfo = provider(
    doc = "The order file of a library's module pass.",
    fields = {"files": "list with the order file, empty without a module pass"},
)

def _module_order_aspect_impl(target, _ctx):
    return [_ModuleOrderInfo(files = [
        output
        for action in target.actions
        if action.mnemonic == "FortranModuleOrder"
        for output in action.outputs.to_list()
    ])]

_module_order_aspect = aspect(implementation = _module_order_aspect_impl)

def _module_order_file_impl(ctx):
    files = ctx.attr.library[_ModuleOrderInfo].files
    if len(files) != 1:
        fail("{} has no module pass".format(ctx.attr.library.label))
    return [DefaultInfo(files = depset(files))]

_module_order_file = rule(
    implementation = _module_order_file_impl,
    attrs = {"library": attr.label(aspects = [_module_order_aspect], mandatory = True)},
)

def module_edges_test(name, edges):
    """Builds libraries and checks which of their sources come after which others.

    Args:
        name: name of the test
        edges: for each library of this package, by name, a dict from a source
            to the sources it comes after, as paths in this package. a source
            that comes after none is left out
    """
    args = ["$(rlocationpath :{}_edges)".format(name), native.package_name()]
    data = [":{}_edges".format(name), "@bazel_tools//tools/bash/runfiles"]
    lines = []
    for library, after in edges.items():
        order = "{}_{}_order".format(name, library)
        _module_order_file(
            name = order,
            testonly = True,
            library = ":" + library,
            tags = ["manual"],
        )
        args.append("{}=$(rlocationpath :{})".format(library, order))
        data += [":" + library, ":" + order]
        lines += [
            "{}: {} after {}".format(library, source, earlier)
            for source, earlier_ones in after.items()
            for earlier in earlier_ones
        ]
    write_file(
        name = name + "_edges",
        testonly = True,
        out = name + ".edges",
        content = sorted(lines) + [""],
        newline = "unix",
        tags = ["manual"],
    )
    sh_test(
        name = name,
        size = "small",
        srcs = ["module_edges_test.sh"],
        args = args,
        data = data,
    )
