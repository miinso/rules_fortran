! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

module simple_preprocessed_mod
    implicit none
#ifdef USE_MPI
    integer :: mpi_enabled = 1
#endif
end module
