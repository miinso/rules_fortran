! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

module fortran_cc_interop
    implicit none
contains
    subroutine fortran_wrapper()
        print *, "Fortran module with C dep"
    end subroutine
end module
