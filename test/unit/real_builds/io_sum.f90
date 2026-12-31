! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

! prints, so the link needs the fortran runtime
function io_sum(n, values) bind(c, name = "io_sum") result(total)
    use iso_c_binding, only: c_double, c_int
    implicit none
    integer(c_int), value :: n
    real(c_double), intent(in) :: values(n)
    real(c_double) :: total

    total = sum(values)
    print *, "sum of", n, "values:", total
end function io_sum
