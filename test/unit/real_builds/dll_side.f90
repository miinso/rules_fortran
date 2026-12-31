! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

! lives in a dll, so it runs on the dll's own copy of the fortran runtime
function dll_unit_is_open(unit) bind(c, name = "dll_unit_is_open") result(is_open)
    use iso_c_binding, only: c_int
    implicit none
    integer(c_int), value :: unit
    integer(c_int) :: is_open
    logical :: opened

    inquire(unit = unit, opened = opened)
    is_open = merge(1_c_int, 0_c_int, opened)
end function dll_unit_is_open

subroutine dll_open_unit(unit) bind(c, name = "dll_open_unit")
    use iso_c_binding, only: c_int
    implicit none
    integer(c_int), value :: unit

    open(unit = unit, status = "scratch")
end subroutine dll_open_unit

function dll_argument_count() bind(c, name = "dll_argument_count") result(count)
    use iso_c_binding, only: c_int
    implicit none
    integer(c_int) :: count

    count = command_argument_count()
end function dll_argument_count

subroutine dll_print() bind(c, name = "dll_print")
    implicit none

    print '(a)', "printed by the dll"
end subroutine dll_print
