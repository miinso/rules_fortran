program string_define
  implicit none
  if (GREETING /= "two words") error stop "the define lost its quotes or its blank"
end program string_define
