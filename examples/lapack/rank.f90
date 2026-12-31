! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

! Scenario: a factorization that stops early tells how much it left
! Given a complex 8x6 matrix whose columns are independent
! When a program asks cgeqp3rk and zgeqp3rk for 3 columns
! Then each returns the largest column that is left, as a part of the largest column of the matrix

! Scenario: a matrix of full rank keeps its rank
! Given the same matrix
! When a program asks cgeqp3rk and zgeqp3rk for all 6 columns
! Then each finds rank 6

program rank
    implicit none
    integer, parameter :: m = 8, n = 6, lwork = 1000
    integer :: i, j, k, info, jpiv(n), iwork(n)
    complex(4) :: a_c(m, n), tau_c(n), work_c(lwork)
    complex(8) :: a_z(m, n), tau_z(n), work_z(lwork)
    real(4) :: rwork_c(2 * n), left_c, part_c
    real(8) :: rwork_z(2 * n), left_z, part_z, largest

    ! a tolerance below 0 is off, so the count of columns alone ends the work
    call fill()
    call cgeqp3rk(m, n, 0, 3, -1.0, -1.0, a_c, m, k, left_c, part_c, jpiv, tau_c, work_c, lwork, rwork_c, iwork, info)
    print '(A,I0,2(A,ES12.5))', 'cgeqp3rk: rank ', k, ', left ', left_c, ', part ', part_c
    if (info /= 0 .or. k /= 3 .or. .not. abs(part_c * largest - left_c) < 1e-5) stop 1

    call zgeqp3rk(m, n, 0, 3, -1.0d0, -1.0d0, a_z, m, k, left_z, part_z, jpiv, tau_z, work_z, lwork, rwork_z, iwork, info)
    print '(A,I0,2(A,ES12.5))', 'zgeqp3rk: rank ', k, ', left ', left_z, ', part ', part_z
    if (info /= 0 .or. k /= 3 .or. .not. abs(part_z * largest - left_z) < 1d-13) stop 1

    call fill()
    call cgeqp3rk(m, n, 0, n, -1.0, -1.0, a_c, m, k, left_c, part_c, jpiv, tau_c, work_c, lwork, rwork_c, iwork, info)
    print '(A,I0)', 'cgeqp3rk: rank ', k
    if (info /= 0 .or. k /= n) stop 1

    call zgeqp3rk(m, n, 0, n, -1.0d0, -1.0d0, a_z, m, k, left_z, part_z, jpiv, tau_z, work_z, lwork, rwork_z, iwork, info)
    print '(A,I0)', 'zgeqp3rk: rank ', k
    if (info /= 0 .or. k /= n) stop 1

contains

    ! the diagonal is larger than the rest of each column
    subroutine fill()
        do j = 1, n
            do i = 1, m
                a_z(i, j) = cmplx(1.0d0 / (i + j), merge(3.0d0, 0.0d0, i == j), 8)
            end do
        end do
        a_c = cmplx(a_z, kind=4)
        jpiv = 0
        largest = maxval([(norm2([real(a_z(:, j)), aimag(a_z(:, j))]), j = 1, n)])
    end subroutine
end program
