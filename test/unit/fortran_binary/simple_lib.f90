! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

module simple_lib
    implicit none
contains
    subroutine greet()
        print *, "Hello from library"
    end subroutine
end module
