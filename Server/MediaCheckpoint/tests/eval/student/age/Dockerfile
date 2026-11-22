# still-student-eval-age:local: the student eval image plus OpenCV (YuNet face detector, MIT) for the
# age-signal evaluation (docs/ON-DEVICE-MODEL.md, "an age signal that can only lower exclusion").
# A separate tag, so the student training image and its runs are unchanged.
#   docker build -t still-student-eval-age:local tests/eval/student/age
ARG BASE=still-student-eval:local
FROM ${BASE}
USER root
RUN pip install --no-cache-dir opencv-python-headless==4.10.0.84
ENTRYPOINT []
