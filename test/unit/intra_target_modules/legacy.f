! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

      integer function legacy()
      use scaled
      implicit none
      legacy = scaled_base
      end function legacy
