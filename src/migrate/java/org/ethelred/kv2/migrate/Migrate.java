/* (C) Edward Harman and contributors 2026 */
package org.ethelred.kv2.migrate;

import java.sql.DriverManager;
import java.sql.SQLException;
import liquibase.Liquibase;
import liquibase.database.DatabaseFactory;
import liquibase.database.jvm.JdbcConnection;
import liquibase.exception.LiquibaseException;
import liquibase.resource.ClassLoaderResourceAccessor;

/** Applies the database changelog. Run at deployment time, never by the server. */
public final class Migrate {
    private Migrate() {}

    public static void main(String[] args) throws SQLException, LiquibaseException {
        run(require("DB_URL"), require("DB_USERNAME"), require("DB_PASSWORD"));
    }

    public static void run(String url, String username, String password) throws SQLException, LiquibaseException {
        try (var conn = DriverManager.getConnection(url, username, password)) {
            var database = DatabaseFactory.getInstance().findCorrectDatabaseImplementation(new JdbcConnection(conn));
            var liquibase = new Liquibase("db/liquibase-changelog.xml", new ClassLoaderResourceAccessor(), database);
            liquibase.update("");
        }
    }

    private static String require(String name) {
        var value = System.getenv(name);
        if (value == null || value.isEmpty()) {
            throw new IllegalStateException(name + " is not set");
        }
        return value;
    }
}
