/*
 * DataCloudConnectQuerier.cls
 *
 * The one class that names ConnectApi.CdpQuery, Data Cloud's ANSI SQL query.
 * That type does not compile in an org without Data Cloud, so nothing else
 * names this class: DataCloudValueController.connectQuerier() finds it by
 * name, and scripts/deploy-salesforce.sh leaves it out of a deploy to an org
 * that has no Data Cloud (the install test's scratch org).
 */
public with sharing class DataCloudConnectQuerier implements DataCloudValueController.Querier {

    public List<Map<String, Object>> query(String sql) {
        ConnectApi.CdpQueryInput input = new ConnectApi.CdpQueryInput();
        input.sql = sql;
        ConnectApi.CdpQueryOutput output = ConnectApi.CdpQuery.queryAnsiSql(input);
        if (output == null || output.data == null) return new List<Map<String, Object>>();
        // Rows are read straight from output.data, a map of column to
        // value each. Not through JSON: in a real org JSON.serialize of
        // the output throws "Attempt to de-reference a null object", and
        // of output.data "Type unsupported in JSON: LinkedTreeMap", so a
        // round trip answered every query, even COUNT(*), with no rows
        // (Nov 27, docs/TROUBLESHOOTING.md).
        return DataCloudValueController.copyRows(output.data);
    }
}
