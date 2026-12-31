! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

! passes while the limit holds: only the program's copy of the runtime gets the command line
program dll_argument_limit
    use iso_c_binding, only: c_int
    implicit none
    interface
        function dll_argument_count() bind(c, name = "dll_argument_count") result(count)
            import :: c_int
            integer(c_int) :: count
        end function dll_argument_count
    end interface

    if (command_argument_count() /= 1) error stop "setup: the test passes one argument"
    if (dll_argument_count() /= 0) then
        error stop "the dll sees the command line: the limit is gone, update docs/examples/interop.md"
    end if
end program dll_argument_limit
