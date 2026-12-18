defmodule Hexpm.PackageReportsTest do
  use Hexpm.DataCase, async: true
  use Oban.Testing, repo: Hexpm.RepoBase

  import Mox

  alias Hexpm.Emails.OutboxEntry
  alias Hexpm.PackageReports
  alias Hexpm.PackageReports.{Disclosure, ErasureWorker, Maintainers, Report}

  setup :verify_on_exit!

  describe "Report.changeset/2" do
    test "requires vulnerability confirmations" do
      changeset =
        Report.changeset(%Report{}, %{
          reason: "vulnerability",
          summary: "Unsafe parsing",
          description: "Details"
        })

      assert errors_on(changeset).confirms_criteria == "must be confirmed"
      assert errors_on(changeset).confirms_in_scope == "must be confirmed"
    end

    test "accepts every supported reason without CNA confirmations" do
      for reason <- ~w(malware spam copyright_infringement other) do
        assert %{valid?: true} =
                 Report.changeset(%Report{}, %{
                   reason: reason,
                   summary: "Package report",
                   description: "Details"
                 })
      end
    end

    test "bounds the summary and the description in codepoints" do
      attrs = %{reason: "other", summary: "Package report", description: "Details"}

      assert Report.changeset(%Report{}, %{attrs | summary: codepoints_string(200)}).valid?

      assert Report.changeset(%Report{}, %{attrs | description: codepoints_string(100_000)}).valid?

      changeset = Report.changeset(%Report{}, %{attrs | summary: codepoints_string(201)})
      assert errors_on(changeset).summary == "should be at most 200 character(s)"

      changeset = Report.changeset(%Report{}, %{attrs | description: codepoints_string(100_001)})
      assert errors_on(changeset).description == "should be at most 100000 character(s)"
    end

    test "rejects line breaks in the email subject summary" do
      changeset =
        Report.changeset(%Report{}, %{
          reason: "other",
          summary: "First line\nBcc: attacker@example.com",
          description: "Details"
        })

      assert errors_on(changeset).summary == "must be one line"
    end
  end

  describe "record_disclosure/1" do
    test "records each user once" do
      user = insert(:user)

      PackageReports.record_disclosure([user, user])
      PackageReports.record_disclosure([user])

      assert [%Disclosure{user_id: user_id}] = Repo.all(Disclosure)
      assert user_id == user.id
    end
  end

  describe "ErasureWorker" do
    test "sends the username and email to Varsel" do
      expect(Hexpm.PackageReports.Varsel.Mock, :erase, fn person ->
        assert person == %{username: "deleted", email: "deleted@example.com"}
        :ok
      end)

      assert :ok =
               perform_job(ErasureWorker, %{
                 "username" => "deleted",
                 "email" => "deleted@example.com"
               })
    end

    test "retries when Varsel is unavailable" do
      expect(Hexpm.PackageReports.Varsel.Mock, :erase, fn _person -> {:error, :unavailable} end)

      assert {:error, :unavailable} =
               perform_job(ErasureWorker, %{"username" => "deleted", "email" => nil})
    end
  end

  describe "submit/3" do
    test "sends vulnerability reports to Varsel" do
      reporter = insert(:user, username: "reporter", full_name: "Report Person")
      maintainer = insert(:user, username: "maintainer", full_name: "Maintain Person")

      package =
        insert(:package,
          name: "reported_package",
          package_owners: [build(:package_owner, user: maintainer)]
        )

      expect(Hexpm.PackageReports.Varsel.Mock, :submit, fn report ->
        assert report == %{
                 summary: "Unsafe parsing",
                 description: "A crafted document can execute code.",
                 package: "reported_package",
                 maintainers: [
                   %{
                     name: "Maintain Person",
                     username: "maintainer",
                     email: Hexpm.Accounts.User.email(maintainer, :primary)
                   }
                 ],
                 reporter: %{
                   name: "Report Person",
                   username: "reporter",
                   email: Hexpm.Accounts.User.email(reporter, :primary)
                 }
               }

        {:ok,
         %{
           id: "report-id",
           url: "https://cna.erlef.org/reports/report-id",
           sign_in_url: "https://cna.erlef.org/sign-in/hex?return-url=/reports/report-id"
         }}
      end)

      assert {:ok, %{id: "report-id"}} =
               PackageReports.submit(package, reporter, %{
                 reason: "vulnerability",
                 summary: "Unsafe parsing",
                 description: "A crafted document can execute code.",
                 confirms_criteria: "true",
                 confirms_in_scope: "true"
               })

      saved_report = Repo.one!(Report)

      assert saved_report.reason == :vulnerability
      assert saved_report.summary == nil
      assert saved_report.description == nil
      assert saved_report.status == :submitted
      assert saved_report.triage_status == nil
      assert saved_report.package_id == package.id
      assert saved_report.reporter_id == reporter.id
      assert saved_report.external_id == "report-id"
      assert saved_report.external_url == "https://cna.erlef.org/reports/report-id"

      assert saved_report.external_sign_in_url ==
               "https://cna.erlef.org/sign-in/hex?return-url=/reports/report-id"

      refute Repo.exists?(OutboxEntry)

      assert Repo.all(from(d in Disclosure, select: d.user_id, order_by: d.user_id)) ==
               Enum.sort([reporter.id, maintainer.id])
    end

    test "records failed vulnerability delivery attempts" do
      reporter = insert(:user)
      package = insert(:package)

      expect(Hexpm.PackageReports.Varsel.Mock, :submit, fn _report ->
        {:error, :unavailable}
      end)

      assert {:error, :unavailable} =
               PackageReports.submit(package, reporter, %{
                 reason: "vulnerability",
                 summary: "Unsafe parsing",
                 description: "Details",
                 confirms_criteria: "true",
                 confirms_in_scope: "true"
               })

      assert %Report{
               reason: :vulnerability,
               summary: nil,
               description: nil,
               status: :failed,
               package_id: package_id,
               reporter_id: reporter_id,
               external_id: nil
             } = Repo.one!(Report)

      # Varsel may have stored the report even though no response arrived.
      assert Repo.get_by(Disclosure, user_id: reporter.id)

      assert package_id == package.id
      assert reporter_id == reporter.id
    end

    test "queues the report to support and a copy to the reporter" do
      reporter = insert(:user, username: "reporter", full_name: "Report Person")
      package = insert(:package, name: "spam_package")

      assert {:ok, :email} =
               PackageReports.submit(package, reporter, %{
                 reason: "spam",
                 summary: "Generated package",
                 description: "The package contains generated advertisements."
               })

      saved_report = Repo.one!(Report)
      reporter_email = Hexpm.Accounts.User.email(reporter, :primary)
      admin_url = "http://localhost:5000/dashboard/admin/reports/#{saved_report.id}"

      assert saved_report.reason == :spam
      assert saved_report.status == :submitted
      assert saved_report.triage_status == :open
      assert saved_report.package_id == package.id
      assert saved_report.package_data == %{"name" => "spam_package", "repository" => "hexpm"}
      assert saved_report.reporter_id == reporter.id

      assert [support, copy] = Repo.all(from(e in OutboxEntry, order_by: e.id))

      for entry <- [support, copy] do
        assert entry.category == "package.report"
        assert entry.group_key == "package-report:#{saved_report.id}"
        assert entry.scope_key == "package:#{package.id}"

        assert entry.email["subject"] ==
                 "Hex.pm - Package spam_package was reported: Generated package"

        assert entry.email["text_body"] =~ "Reason: Spam"
        assert entry.email["text_body"] =~ "http://localhost:5000/packages/spam_package"
      end

      assert support.type == "package_report"
      assert support.email["to"] == [%{"name" => "", "address" => "support@hex.pm"}]
      assert support.email["cc"] == []

      assert support.email["reply_to"] == %{
               "name" => "Report Person",
               "address" => reporter_email
             }

      assert support.email["text_body"] =~ "Triage: #{admin_url}"
      assert support.email["html_body"] =~ admin_url

      assert copy.type == "package_report_copy"
      assert copy.email["to"] == [%{"name" => "Report Person", "address" => reporter_email}]
      assert copy.email["reply_to"] == %{"name" => "", "address" => "support@hex.pm"}
      assert copy.email["text_body"] =~ "A copy of the report you sent"
      refute copy.email["text_body"] =~ "/dashboard/admin"
      refute copy.email["html_body"] =~ "/dashboard/admin"
    end

    test "rejects a reporter without a verified primary email" do
      reporter =
        insert(:user,
          emails: [build(:email, primary: true, verified_at: nil)]
        )

      assert {:error, :unverified_primary_email} =
               PackageReports.submit(insert(:package), reporter, %{
                 reason: "other",
                 summary: "Question",
                 description: "Details"
               })

      refute Repo.exists?(OutboxEntry)
      refute Repo.exists?(Report)
    end
  end

  describe "Maintainers.for_package/1" do
    test "expands public organization owners to admins and filters unverified addresses" do
      organization = insert(:organization)
      admin = insert(:user, username: "org_admin", full_name: "Org Admin")
      member = insert(:user, username: "org_member")
      direct = insert(:user, username: "direct_owner", full_name: nil)

      unverified =
        insert(:user,
          username: "unverified_owner",
          emails: [build(:email, primary: true, verified_at: nil)]
        )

      insert(:organization_user, organization: organization, user: admin, role: "admin")
      insert(:organization_user, organization: organization, user: member, role: "read")

      package =
        insert(:package,
          package_owners: [
            build(:package_owner, user: direct),
            build(:package_owner, user: organization.user),
            build(:package_owner, user: unverified)
          ]
        )

      maintainers = Maintainers.for_package(package)

      assert MapSet.new(maintainers, & &1.username) == MapSet.new(["direct_owner", "org_admin"])
      assert Enum.find(maintainers, &(&1.username == "direct_owner")).name == "direct_owner"
      refute Enum.any?(maintainers, &(&1.username == member.username))
      refute Enum.any?(maintainers, &(&1.username == unverified.username))
    end

    test "includes private repository admins even without package ownership" do
      repository = insert(:repository)
      admin = insert(:user, username: "private_admin")
      member = insert(:user, username: "private_member")
      direct = insert(:user, username: "private_owner")

      insert(:organization_user,
        organization: repository.organization,
        user: admin,
        role: "admin"
      )

      insert(:organization_user,
        organization: repository.organization,
        user: member,
        role: "read"
      )

      package =
        insert(:package,
          repository: repository,
          repository_id: repository.id,
          package_owners: [build(:package_owner, user: direct)]
        )

      assert package
             |> Maintainers.for_package()
             |> Enum.map(& &1.username)
             |> MapSet.new() == MapSet.new(["private_admin", "private_owner"])
    end

    test "uses all organization members when an organization has no admins" do
      organization = insert(:organization)
      writer = insert(:user, username: "org_writer")
      reader = insert(:user, username: "org_reader")

      insert(:organization_user, organization: organization, user: writer, role: "write")
      insert(:organization_user, organization: organization, user: reader, role: "read")

      package =
        insert(:package,
          package_owners: [build(:package_owner, user: organization.user)]
        )

      assert package
             |> Maintainers.for_package()
             |> Enum.map(& &1.username)
             |> MapSet.new() == MapSet.new(["org_reader", "org_writer"])
    end

    test "falls back to members when no admin has a verified primary email" do
      organization = insert(:organization)

      admin =
        insert(:user,
          username: "unverified_admin",
          emails: [build(:email, primary: true, verified_at: nil)]
        )

      member = insert(:user, username: "verified_member")
      insert(:organization_user, organization: organization, user: admin, role: "admin")
      insert(:organization_user, organization: organization, user: member, role: "read")

      package =
        insert(:package,
          package_owners: [build(:package_owner, user: organization.user)]
        )

      assert [%{username: "verified_member"}] = Maintainers.for_package(package)
    end
  end
end
