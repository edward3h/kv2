/* (C) Edward Harman and contributors 2026 */
package org.ethelred.kv2.data;

import static org.junit.jupiter.api.Assertions.assertFalse;

import com.zaxxer.hikari.HikariDataSource;
import org.junit.jupiter.api.Test;
import org.testcontainers.containers.MySQLContainer;

class DataSourceFactoryTest {

    @Test
    void creatingTheDataSourceDoesNotMigrate() throws Exception {
        try (var mysql = new MySQLContainer<>("mysql:8.4")) {
            mysql.start();
            record Impl(String url, String driverClassName, String username, String password)
                    implements DataSourceConfig {}
            var config =
                    new Impl(mysql.getJdbcUrl(), "com.mysql.cj.jdbc.Driver", mysql.getUsername(), mysql.getPassword());

            try (var ds = (HikariDataSource) new DataSourceFactory().dataSource(config);
                    var conn = ds.getConnection();
                    var tables = conn.getMetaData().getTables(mysql.getDatabaseName(), null, "%", null)) {
                assertFalse(tables.next(), "no tables should have been created");
            }
        }
    }
}
