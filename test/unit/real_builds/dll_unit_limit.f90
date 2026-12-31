! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

! passes while the limit holds: the dll has its own table of units
program dll_unit_limit
    use iso_c_binding, only: c_int
    implicit none
    interface
        function dll_unit_is_open(unit) bind(c, name = "dll_unit_is_open") result(is_open)
            import :: c_int
            integer(c_int), value :: unit
            integer(c_int) :: is_open
        end function dll_unit_is_open
        subroutine dll_open_unit(unit) bind(c, name = "dll_open_unit")
            import :: c_int
            integer(c_int), value :: unit
        end subroutine dll_open_unit
    end interface
    logical :: opened

    open(unit = 10, status = "scratch")
    inquire(unit = 10, opened = opened)
    if (.not. opened) error stop "setup: unit 10 is not open in the program"
    if (dll_unit_is_open(10_c_int) /= 0) then
        error stop "the dll sees the program's unit: the limit is gone, update docs/examples/interop.md"
    end if
    close(10)

    ! and the other way around
    call dll_open_unit(11_c_int)
    if (dll_unit_is_open(11_c_int) /= 1) error stop "setup: unit 11 is not open in the dll"
    inquire(unit = 11, opened = opened)
    if (opened) then
        error stop "the program sees the dll's unit: the limit is gone, update docs/examples/interop.md"
    end if
end program dll_unit_limit
