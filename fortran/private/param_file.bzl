# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

"""Arguments in a param file (@file) that flang or gfortran reads."""

# the backslash first, so the ones put in front of the others stay single.
# \013 is a vertical tab, \014 a form feed. with the line break these are the
# characters of bazel's own param files for gcc and clang
_SPECIAL_CHARACTERS = ["\\", "'", "\"", " ", "\t", "\r", "\013", "\014"]

def param_file_arg(arg):
    """One argument as a param file in the "multiline" format must hold it.

    the "shell" format of bazel puts single quotes around an argument. llvm and
    gcc up to 14 read a backslash inside them as an escape, newer gcc does not.
    a backslash in front of a special character reads the same everywhere. only
    a line break needs quotes: gcc 15 and newer drop it after a backslash.

    Args:
        arg: the argument as the compiler must see it

    Returns:
        the line for the param file
    """
    if not arg:
        return "''"
    for character in _SPECIAL_CHARACTERS:
        arg = arg.replace(character, "\\" + character)
    return arg.replace("\n", "'\n'")

def add_param_file_args(args, values):
    """Adds strings to an Args object that goes into a param file.

    Args:
        args: the Args object
        values: list of strings, one argument each
    """
    args.add_all([param_file_arg(value) for value in values])

def param_file_path(file):
    """map_each function for a File in a param file: its path."""
    return param_file_arg(file.path)

def use_param_file(args):
    """Makes args go to the compiler in a param file. add strings and Files with the functions above.

    always in a file: a long command line fails on windows and linux, and the
    backslashes are only right in a file
    """
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
