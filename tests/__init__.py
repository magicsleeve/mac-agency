"""macAgency 테스트.

테스트 모듈이 macagency를 import하기 전에 이 패키지가 먼저 로드된다. 사용자의 실제 로그·대기열·설치 기록과
SwiftBar, lsappinfo를 건드리지 않도록 기본 환경을 임시 폴더로 돌린다.
"""

import os
import tempfile

_TMP = tempfile.mkdtemp(prefix="macagency-test-")
os.environ["MACAGENCY_HOME"] = os.path.join(_TMP, "home")
os.environ["MACAGENCY_LOG_FILE"] = os.path.join(_TMP, "hook.log")
os.environ["MACAGENCY_STATE_DIR"] = os.path.join(_TMP, "pending")
os.environ["MACAGENCY_NO_SWIFTBAR_REFRESH"] = "1"
os.environ["MACAGENCY_FRONTMOST"] = ""
os.environ["MACAGENCY_LANG"] = "ko"  # 시스템 언어 대신. 문구를 비교하는 테스트는 한국어 기준
