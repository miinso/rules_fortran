! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

subroutine greet() bind(c, name = "greet")
    implicit none
    print *, "hello"
end subroutine greet
