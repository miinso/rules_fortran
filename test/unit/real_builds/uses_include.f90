! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

program uses_include
  implicit none
  include "limit.inc"
  if (limit /= 10) error stop "not the limit of the include file"
end program uses_include
