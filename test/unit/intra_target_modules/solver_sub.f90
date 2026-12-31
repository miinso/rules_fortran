! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

submodule (solver) solver_impl
  implicit none
contains
  module function solve() result(r)
    integer :: r
    r = base + 1
  end function solve
end submodule solver_impl
