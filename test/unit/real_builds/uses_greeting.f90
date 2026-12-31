! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

program uses_greeting
  use greeting, only: text
  implicit none
  if (text /= "two words") error stop "the string is not the one of the BUILD file"
end program uses_greeting
