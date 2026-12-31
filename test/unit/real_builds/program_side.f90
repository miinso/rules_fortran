! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

! linked into the test itself, so it runs on the program's copy of the fortran runtime
subroutine program_print() bind(c, name = "program_print")
    implicit none

    print '(a)', "printed by the program"
end subroutine program_print

subroutine program_flush() bind(c, name = "program_flush")
    implicit none

    flush(6)
end subroutine program_flush
