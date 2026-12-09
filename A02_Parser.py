# Investment Portfolio Management System

'''
The purpose of this script is to analyze a OFX csv download file, extract valuable insights,
format all data into one table, and write the results to a SQL database.
'''

# Import the modules
import pandas as pd 
import datetime as dt 
import sqlite3
import logging 
import io
import os
from dotenv import load_dotenv
from A04_Functions import InvestmentFunctions

# Define a new class for the investent parser
class InvestmentParser:

    # Define the init method to initialize the class
    def __init__(self):

        # Load dot env to get out configuration file
        load_dotenv(dotenv_path = '/app/data/env/.env')
        logging.basicConfig(filename = os.getenv('LOG_PATH'), level = logging.INFO, format = '%(asctime)s | %(levelname)s | %(message)s')

        # Define the variables needed for the class
        self.conn = sqlite3.connect(os.getenv('DB_PATH')) # Connects to database
        self.now = dt.datetime.now() # Gets the current date

        last_complete_month = self.now.replace(day = 1) - dt.timedelta(days = 1)
        self.date_id = int(last_complete_month.strftime('%Y%m'))  # e.g. 202606
        self.cost_basis = pd.read_sql_query('SELECT * FROM Symbol', self.conn) # Reads the symbol table 

        self.file_path = os.getenv('DWN_PATH') # Sets the file path to the statement
        self.div_reinv = os.getenv('DIV_RE') # Variable to indicate if dividends are reinvested
        self.Inv_Func = InvestmentFunctions() # Initializes the investment functions class

    # Make a very short method to assess if the data already exists (so we will not run the pipeline again)
    def already_processed(self) -> bool:
        return self.Inv_Func.check_existing_data('Portfolio_Overview', self.conn)

    # Now, we are going to define the function to do the parsing of the statements 
    def parse_csv(self):

        # We are going to define some try blocks to provide error handling
        try:
            with open(self.file_path, 'r') as f: # Opens the file 
                lines = f.readlines() # Creates a list of all lines in the CSV file 
        except Exception as e:
            logging.error(f'There was an error reading the data: {e}')
            raise 
        
        # There are 2 tables in the csv file. The first table contains general information, the second one contains transaction data 
        # We need to split the file (and the corresponding tables) into two separate dataframes, and find the index of the row where the second table starts 
        try:
            split_index = next(i for i, line in enumerate(lines) if 'Trade Date' in line) # Returns the index of the the line with trade (forceably iterates)
        
            holdings_text = ''.join(lines[1:split_index]) # Concatenates a list of strings into one string 
            transactions_text = ''.join(lines[split_index:]) # The quotes at the beginning denote the separator so there is none here 

            self.df_holdings = pd.read_csv(io.StringIO(holdings_text), header = None) # Creates an in memory file object that read_csv can read
            self.df_transactions = pd.read_csv(io.StringIO(transactions_text), header = None) # Same thing here 

            # Update the log
            logging.info('1) Successfully read the the statement')

        # Now, we are going to provide an except block in case of an error 
        except Exception as e:
            logging.error(f'There was an error splitting the tables {e}', exc_info = True)
            raise 

    # Now, we are going to define a function to format the data 
    def data_format(self): 

        # Take the holdings and transactions data frames and select their columns as well as format them 
        try:
            # Select the relevant columns from each data frame and rename them 
            self.df_holdings = self.df_holdings.iloc[:, [2, 3, 5]]
            self.df_transactions = self.df_transactions.iloc[:, [1, 3, 6, 9]]

            self.df_holdings.columns = ['Symbol_ID', 'Shares', 'Total_Value']
            self.df_holdings = self.df_holdings[self.df_holdings['Symbol_ID'] != 'VMFXX'] # Do it here b/c later, we merge with the transaction table 
            self.df_transactions.columns = ['Date', 'Transaction_Type', 'Symbol_ID', 'Amount'] # Keeping all rows in the holdings table only
    
            # Create the date ID column in the transactions table and filter to the relevant transaction types
            transaction_type = ['Dividend', 'Buy', 'Sell']
            self.df_transactions['Date_ID'] = self.date_id # Makes the date ID column
            transactions = (self.df_transactions['Date_ID'] == self.date_id) & (self.df_transactions['Transaction_Type'].isin(transaction_type))

            # Filter transactions to only include transaction types and remove VMFXX transactions (this is a money market fund which is not relevant to our analysis)
            self.df_transactions = self.df_transactions[transactions]
            self.df_transactions = self.df_transactions[self.df_transactions['Symbol_ID'] != 'VMFXX']

            # Return the variables that we need later
            logging.info('2) Successfully parsed the tables and formatted the data')
            return self.df_holdings
    
        # Now, we are going to provide an except block in case of an error 
        except Exception as e:
            logging.error(f'There was an error with column selection and data formatting {e}', exc_info = True)
            raise 

    # Define a function to write the data to the SQL
    def write_sql(self):

        # Now, we are going to define another try block to provide some error handling 
        try:

            # --------------SYMBOL DATA WRITE-----------------
            if not self.Inv_Func.check_existing_data('Transactions', self.conn) == True:
                self.df_symbol = self.Inv_Func.parse_costbasis_pdf()
                
                self.df_symbol.to_sql('Symbol', self.conn, if_exists = 'replace', index = False)
                logging.info('4) Successfully overwrote the data to symbol table')
            else:
                logging.info('4) There is existing data in the Transactions / Symbol table for this period. Skipping the overwrite step')

            # ---------------TRANSACTION DATA WRITE-----------------
            if self.Inv_Func.check_existing_data('Transactions', self.conn) == True: 
                logging.info('5) There is existing data in the transactions table for this period. Skipping the append step')
            else:
                logging.info('5) Successfully appended data to transactions table')
                self.df_transactions.to_sql('Transactions', self.conn, if_exists = 'append', index = False)

            # ---------------PORTFOLIO DATA WRITE-----------------
            if self.Inv_Func.check_existing_data('Portfolio_Overview', self.conn) == True:
                logging.info('6) There is existing data in the portfolio table for this period. Skipping the append step')
            else:
                self.df_holdings['Date_ID'] = self.date_id
                self.df_holdings = self.df_holdings[['Date_ID', 'Symbol_ID', 'Shares', 'Total_Value']] # Select only relevant columns 

                self.df_holdings.to_sql('Portfolio_Overview', self.conn, if_exists = 'append', index = False)
                logging.info('6) Successfully appended the data to portfolio table')

            # Close the database connection
            self.conn.close()

        except Exception as e:
            logging.error(f'There was an error writing the data to the SQL database {e}',exc_info = True)
            raise 

        # Add a finally block to close the database connection
        finally:
            self.conn.close()

# Call the class
if __name__ == '__main__':
    parser = InvestmentParser()

    # Evaluate if the check in the init method is true or not
    if parser.already_processed() == False:

        # Log the first line to the log file
        logging.info('----------Date Pipeline Started----------')

        # Call all of the necessary methods to parse and format the data 
        parser.parse_csv()
        parser.data_format()
        parser.write_sql()

    # Provide the corresponding else block
    else:
        logging.info('----------Data Pipeline Skipped----------')
        logging.info('PARSER: Preventing double write. Not writing data to DB again')