"""Assertions for the synthetic EDT qualification contract."""

CANARY_PATH = "CommonModules/ITLСерверныйОбщийМодуль/Ext/Module.bsl"


def assert_expected_result(result, expected_problem):
    """Check scope and cardinality without depending on EDT wording."""
    findings = result.get("findings", [])
    if expected_problem:
        assert result.get("count", 0) > 0 and any(
            item.get("path") == CANARY_PATH for item in findings
        ), result
    else:
        assert result.get("count") == 0, result
