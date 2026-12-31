! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

! how far two runs of the same eigenvalues are apart: ?evdif of eigenvalue-checks.patch.
! the tests of lapack fail from 10 on (gd) or from 20 on (ed)

program evdif_test
    implicit none
    integer, parameter :: n = 4
    real(4), external :: sevdif, cevdif
    real(8), external :: devdif, zevdif
    ! a large one, a pair, and one that is far smaller
    complex(8), parameter :: x(n) = [complex(8) :: (4, 0), (1, 2), (1, -2), (1d-9, 0)]
    complex(8), parameter :: same(n) = 0
    real(8) :: nan
    integer :: failures = 0

    nan = 0
    nan = nan / nan

    ! Scenario: two runs with the same eigenvalues are not apart
    ! Given two runs that give the same eigenvalues
    ! When a test compares them
    ! Then the distance is 0
    call check('same', all(apart(same, .false.) == 0))

    ! Scenario: rounding passes
    ! Given a second run that is off by 3 units of rounding in each eigenvalue
    ! When a test compares them
    ! Then the distance is over 0 and under the limit
    call check('rounding', all(apart(3 * x, .true.) > 0 .and. apart(3 * x, .true.) < 10))

    ! Scenario: rounding of the large eigenvalues passes in a small one
    ! Given a second run whose smallest eigenvalue is off by one unit of rounding of the largest
    ! When a test compares them
    ! Then the distance is under the limit
    call check('small one', all(apart([same(1:3), x(1)], .true.) < 10))

    ! Scenario: a wrong eigenvalue fails
    ! Given a second run with one eigenvalue of the wrong sign
    ! When a test compares them
    ! Then the distance is over each limit
    call check('wrong sign', all(apart([-2 * x(1), same(2:4)], .false.) > 1000))

    ! Scenario: a wrong imaginary part fails
    ! Given a second run that gives a pair as two real eigenvalues
    ! When a test compares them
    ! Then the distance is over each limit
    call check('imaginary', all(apart([same(1), (0d0, -2d0), (0d0, 2d0), same(4)], .false.) > 1000))

    ! Scenario: a nan fails, wherever it is
    ! Given a run with a nan as its first or as its last eigenvalue
    ! When a test compares it with a good run
    ! Then the distance is over each limit
    call check('nan first', all(apart([cmplx(nan, 0, 8), same(2:4)], .false.) > 1000))
    call check('nan last', all(apart([same(1:3), cmplx(nan, 0, 8)], .false.) > 1000))

    if (failures > 0) stop 1

contains

    ! the distance of x and x + off in s, d, c and z. off counts in units of rounding, or in ones
    function apart(off, in_ulp) result(d)
        complex(8), intent(in) :: off(n)
        logical, intent(in) :: in_ulp
        complex(4) :: x4(n), y4(n)
        complex(8) :: y8(n)
        real(8) :: d(4)
        x4 = cmplx(x, kind=4)
        y4 = cmplx(x + off * merge(real(epsilon(1.0), 8), 1d0, in_ulp), kind=4)
        y8 = x + off * merge(epsilon(1d0), 1d0, in_ulp)
        d(1) = sevdif(n, real(x4), aimag(x4), real(y4), aimag(y4))
        d(2) = devdif(n, real(x), aimag(x), real(y8), aimag(y8))
        d(3) = cevdif(n, x4, y4)
        d(4) = zevdif(n, x, y8)
        print '(4ES12.3)', d
    end function

    subroutine check(name, ok)
        character(*), intent(in) :: name
        logical, intent(in) :: ok
        print '(A,A)', name, merge(': ok    ', ': FAILED', ok)
        if (.not. ok) failures = failures + 1
    end subroutine
end program
