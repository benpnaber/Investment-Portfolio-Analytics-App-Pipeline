# Investment Functions

'''
The purpose of this file is to house numerous functions that are used to support the 
data analysis process that is conducted by my investment portfolio pipeline 
'''

# Import the necessary modules 
import pandas as pd 
import datetime as dt 
import yfinance as yf 
import numpy as np 
import sqlite3
from dotenv import load_dotenv
import os
import io
from dateutil.relativedelta import relativedelta
import pdfplumber

# Define a class to hold all these helper functions
class InvestmentFunctions:

    # Define the __init__method to initialize the class
    def __init__(self):

        # Initialize dot_env
        load_dotenv(dotenv_path = '/app/data/env/.env') # Loads the config file in 

        # Get the data related information 
        self.now = dt.datetime.now() # Gets the current dat
        last_complete_month = self.now.replace(day = 1) - dt.timedelta(days = 1)
        self.date_id = int(last_complete_month.strftime('%Y%m'))  # e.g. 202606
        self.pdf_path = os.getenv('PDF_PATH')

        # Call the helper functions
        self.db_ready = self.check_db_exists() # Check if the database exists and is populated 
        if self.db_ready == True:
            self.get_tickers()
        else:
            self.tickers = []

    # =========================================================================================
    # SHARED: DB LOADING, DATA LOGIC, TICKERS
    # =========================================================================================

    # Define a function to initialize the database and create the tables
    def initialize_db(self):

        # First, we need to create the database file at the user's specified db path
        os.makedirs(os.path.dirname(os.getenv('DB_PATH')), exist_ok = True)
        with sqlite3.connect(os.getenv('DB_PATH')) as conn: 
            cursor = conn.cursor() # Creates the cursor

            # Execute the SQL commands to create the tables 
            cursor.execute('''CREATE TABLE "Asset_Classes" ("Symbol_ID" TEXT, "Date_ID" INTEGER, "cashPosition" REAL, "stockPosition" REAL,
                            "bondPosition" REAL, "preferredPosition" REAL, "convertiblePosition" REAL, "otherPosition"REAL)''')

            cursor.execute('''CREATE TABLE "Metrics" ("Metric_ID" INTEGER NOT NULL UNIQUE, "Date_ID" INTEGER,"Symbol_ID" TEXT, "Month" TEXT,
                            "Year" INTEGER, "Monthly_Return" NUMERIC, "Gain_Loss" NUMERIC, "Gain_Loss (%)" NUMERIC, "Dividend_Yield" NUMERIC,
                            "Sharpe_Ratio" NUMERIC, "S&P500_Return" NUMERIC, PRIMARY KEY("Metric_ID" AUTOINCREMENT))''')

            cursor.execute('''CREATE TABLE "Portfolio_Overview" ("ID" INTEGER NOT NULL, "Date_ID" INTEGER, "Symbol_ID" TEXT,
                            "Shares" NUMERIC, "Total_Value" TEXT, PRIMARY KEY("ID" AUTOINCREMENT))''')

            cursor.execute('''CREATE TABLE "Sector_Weights" ("Symbol_ID" TEXT, "Date_ID" INTEGER, "basic_materials" REAL, "communication_services" REAL,
                            "consumer_cyclical" REAL, "consumer_defensive" REAL, "energy" REAL, "financial_services" REAL, "healthcare" REAL,
                            "industrials" REAL, "realestate" REAL, "technology" REAL, "utilities" REAL)''')

            cursor.execute('''CREATE TABLE "Symbol" ("Symbol_ID" TEXT, "Updated_Cost_Basis" REAL)''')

            cursor.execute('''CREATE TABLE "Transactions" ("Transaction_ID" INTEGER NOT NULL UNIQUE, "Symbol_ID" TEXT, "Date" TEXT,
                            "Date_ID" INTEGER NOT NULL, "Transaction_Type" TEXT, "Amount" NUMERIC, PRIMARY KEY("Transaction_ID" AUTOINCREMENT))''')

    # Define a helper function to get the tables and data from the database
    def _get_data_from_db(self):

        # Make an empty dictinary to hold the data
        self.data = {} 

        # Use the conn from init to create the cursor
        with sqlite3.connect(os.getenv('DB_PATH')) as conn:
            cursor = conn.cursor()
            self.tables = cursor.execute('SELECT name FROM sqlite_master WHERE type = "table"').fetchall() # Gets all table names

            self.tables = [table[0] for table in self.tables] # Unpack the tuples into a list of table names 
            for i in self.tables:
                self.data[i] = cursor.execute(f'SELECT * FROM {i}').fetchall() # Gets all the data 

                # Get the column names out
                columns = columns = [col[1] for col in cursor.execute(f'PRAGMA table_info({i})').fetchall()] # Gets the column names
                self.data[i] = pd.DataFrame(self.data[i], columns = columns) # Converts the data into a data frame 
    
    # Define a new function to evaluate if the database file exists AND is populated (influences what pages are rendered in the R Shiny app)
    def check_db_exists(self):

        # See if we can even connect to the database
        if not os.path.exists(os.getenv('DB_PATH')): # Connects to the database
            self.data = {}; return False # If it does not exist, return false and make the data object empty 
        else:

            # Define a try block
            try:
                with sqlite3.connect(os.getenv('DB_PATH')) as conn:
                    cursor = conn.cursor() # Creates the cursor 
                    tables = [t[0] for t in cursor.execute('SELECT name FROM sqlite_master WHERE type = "table"').fetchall()]

                    # Define the required tables and evaluate if they are present
                    required = ['Portfolio_Overview','Transactions', 'Metrics', 'Symbol', 'Sector_Weights', 'Asset_Classes']
                    if not required or not all(table in tables for table in required):
                        self.data = {}; return False
                    self._get_data_from_db()

                    # Otherwise, we can call the get data function to retrieve it
                    if self.data['Symbol'].empty:
                        return False
                    return True # Return true if the database exists and is populated 

            # Provide the corresponding except block
            except sqlite3.OperationalError:
                return False

    # Define the first function to get the tickers that are needed
    def get_tickers(self):

        # Get all the unique tickers in the portfolio
        data = self.data['Portfolio_Overview']
        data = data[data['Date_ID'] == self.date_id] # Filter to the current month and year

        self.tickers = data['Symbol_ID'].unique().tolist()
        return self.tickers 

    # =========================================================================================
    # PIPELINE: PERFORMANCE METRICS, RISK METRICS
    # =========================================================================================

    # Define another function that determines IF SOME TABLES already have data for this month and year so if we run the pipeline twice, we do not duplicate data
    def check_existing_data(self, table, conn):

        # Get the current month and year
        cursor = conn.cursor() # Creates the cursor 
        data = cursor.execute(f'SELECT * FROM {table} WHERE Date_ID = ?', (self.date_id,)).fetchall() # Gets all the data for the current month and year 

        # Evaluate the length of the data and return true or false depending on if it is populated 
        if len(data) > 0: 
            return True # Meaning the date_ID is in the data 
        else:
            return False

    # Write another function to calculate the geometric mean
    def geometric_mean(self):

        # Initialize a new dictionary
        geo_means = {} 

        # Get the metrics data and group it by date ID and symbol ID
        filtered_metrics = self.metric_date_range('Geometric_Mean')
        grouped = filtered_metrics.groupby('Symbol_ID')

        # ---------------PORTFOLIO GEOMETRIC RETURN----------------
        for symbol_id, group in grouped:
            returns = group['Monthly_Return']  
            returns = returns.dropna() 

            # Calculate the mean
            geo_mean = (1 + returns).prod() ** (1 / len(returns)) - 1 if len(returns) != 0 else 0
            geo_means[symbol_id] = geo_mean
        
        # Convert the dictionary to a data frame
        geo_means_df = (pd.DataFrame.from_dict(geo_means, orient = 'index', columns = ['Geo_Mean_Return'])
                        .reset_index().rename(columns = {'index': 'Symbol_ID'}))
        
        # ---------------SP500 GEOMETRIC RETURN----------------
        sp500 = filtered_metrics['S&P500_Return'].dropna().drop_duplicates() 
        sp500_geo_mean = ((1 + sp500).prod() ** (1 / len(sp500)) - 1 if len(sp500) > 0 else 0)
        geo_means_df['SP500_Geo_Mean_Return'] = sp500_geo_mean
        
        # Return the data
        return geo_means_df.to_json(orient = 'records')

    # Define a function to get the S&P 500 return 
    def get_sp500_return(self): 

        # Get the end and start date of the previous month 
        end = self.now.replace(day = 1) - dt.timedelta(days = 1) # Gets last day of the previous month
        start = end.replace(day = 1) - dt.timedelta(days =1) # Gets the last day of two months ago 

        # Define a try block to download the S&P return 
        try:
            while start.weekday() > 4: # Weekday 4 is Friday (we do not want weekends) 
                start -= dt.timedelta(days = 1)

            # Download the data
            sp500 = yf.download('^GSPC', start = start, end = end, progress = False)['Close'].squeeze()
            start_price = sp500.iloc[0] # Get the first price of the period 

            end_price = sp500.iloc[-1] # Get the last price of the period 
            self.market_return = (end_price - start_price) / start_price

            # Now, we are going to return the market return
            return self.market_return

        # Define an except block for error handling 
        except Exception as e:
            print('There was an error downloading the S&P return: ', e)
            raise

    # Now, we are going to define another function to calculate the dividend yield
    def div_yield(self): 

        # Filter the data
        filtered_transactions = self.metric_date_range('Dividend_Yield')

        # Get the current transactions data and filter to dividend 
        transactions = filtered_transactions[filtered_transactions['Transaction_Type'] == 'Dividend']

        # Get the current income by symbol and the latest shares from the portfolio overview table 
        income = pd.to_numeric(transactions.groupby('Symbol_ID')['Amount'].sum(), errors = 'coerce') # Obtain total income per symbol 
        shares_latest = pd.to_numeric(self.data['Portfolio_Overview'].sort_values('Date_ID').groupby('Symbol_ID')['Shares'].last(), errors = 'coerce') 

        # Calculate the dividends per share and get the current share price per symbol 
        div_per_share = income / shares_latest
        share_price = (pd.to_numeric(self.data['Portfolio_Overview'].loc[self.data['Portfolio_Overview']['Date_ID'] == self.date_id].set_index('Symbol_ID')['Total_Value']) / shares_latest)

        # Calculate the dividend yield and append it to the object
        self.dividend_yield = ((div_per_share / share_price) * 100).round(2) 
        return self.dividend_yield

    # Define a function to obtain the risk free rate 
    def get_rfr(self):

        # We are going to define a try block to download the risk free rate 
        try:
            self.rfr = yf.download('^IRX', period = '1mo', progress = False) # IRX is the 3-month treasury yield 
            rfr_annual = self.rfr['Close'].iloc[-1] / 100 # Divide the risk free rate by 100 to get % form

            # Convert the risk free rate to monthly 
            self.rfr_monthly = (1 + rfr_annual) ** (1 / 12) - 1 # Because it is an annualized rate, we must diivde by 12 
            self.rfr_monthly = self.rfr_monthly.iloc[0]

            # Return the risk free rate
            return self.rfr_monthly 
        
        except Exception as e: # Define an except block to provide error handling 
            print('There was an error downloading the risk free rate', e)
            raise

    # Define a function to get the sharpe ratio
    def sharpe_ratio_calc(self): 

        # Create an empty dictionary and get the risk free monthly
        self.sharpe_dict = {} # Initialize a dictionary 
        self.rfr_monthly = self.get_rfr()
        filtered_metrics = self.metric_date_range('Sharpe_Ratio') # Filters the data to the past 3 years
        
        for name, group in filtered_metrics.groupby('Symbol_ID'): # Name represents each symbol and group represents each grouped data frame 
            x = group['Monthly_Return'].dropna() # Groups NA in monthly returns for the current grouped data frame 

            # Define an if statement that provides error handling features 
            if len(x) < 2:
                self.sharpe_dict[name] = np.nan
                continue 

            # Next, we are going to calculate the values for the sharpe ratio 
            try:
                average = x.mean() # Calculates the mean 
                standard_dev = x.std(ddof = 1) # Ddof = 1 sets # of observations to sample rather than population total

                # Now, we will assign the value 
                self.sharpe_ratio = round((average - self.rfr_monthly) / standard_dev, 4)    
                self.sharpe_dict[name] = self.sharpe_ratio # Assign values to the dictionary

            # Provide the corresponding except block 
            except ZeroDivisionError:
                print('There has been a divide-by-0 error with the calculation')

        # Return the data 
        return self.sharpe_dict 

    # Define a new function that ensures for the return, sharpe ratio, and dividend yield
    def metric_date_range(self, metric):
        last_complete_month = self.now.replace(day=1) - dt.timedelta(days=1)

        # For the sharpe ratio and geometric returns, we are going to do 36 months (we do not have that much data yet)
        if metric == 'Sharpe_Ratio' or metric == 'Geometric_Mean':
            date_id_3yrs_ago = int((last_complete_month - relativedelta(years = 3)).strftime('%Y%m'))
            filtered_metrics = self.data['Metrics'][(self.data['Metrics']['Date_ID'] >= date_id_3yrs_ago) & (self.data['Metrics']['Date_ID'] <= self.date_id)]

            # Return the data
            return filtered_metrics
        
        # For the dividend yield, we are going to filter only to the past 12 months
        if metric == 'Dividend_Yield':
            date_id_1yr_ago = int((last_complete_month - relativedelta(years = 1)).strftime('%Y%m')) # Relativedelta is used to subtract years (which timedelta cannot do)
            filtered_trans = self.data['Transactions'][(self.data['Transactions']['Date_ID'] >= date_id_1yr_ago) & (self.data['Transactions']['Date_ID'] <= self.date_id)]

            # Return the data
            return filtered_trans

    # Next, define a function to obtain the sector weightings 
    def get_etf_sector_weights(self): 

        # Initialize an empty list to hold data frames
        all_dfs = []
        self.get_tickers()

        for ticker in self.tickers:
            etf = yf.Ticker(ticker)
            data = etf.funds_data.sector_weightings

            if data is not None:
                df = pd.DataFrame(list(data.items()), columns = ['Sector', 'Weight'])
                df['Ticker'] = ticker
                all_dfs.append(df)

        # Combine and pivot
        final_df = pd.concat(all_dfs, ignore_index = True) 
        self.sector_weights = final_df.pivot(index = 'Ticker', columns = 'Sector', values = 'Weight').reset_index().rename(columns = {'Ticker': 'Symbol_ID'})

        # Return the individual sector weights
        return self.sector_weights

    # Define another function get the aggregate sector weights for the portfolio 
    def get_portfolio_sector_weights(self, overview = None, etf_sector_weights = None):

        # Evaluate if the overview object is none
        if overview is None:
            overview = self.data['Portfolio_Overview']

        # Evaluate if etf sector weights is none and if it is, call the function 
        if etf_sector_weights is None:
            self.get_etf_sector_weights()
        else:
            self.sector_weights = etf_sector_weights.copy()

        # Pull the cost basis from the DB, exclude non-equity holdings, and merge on ticker
        overview = overview[['Symbol_ID', 'Total_Value']].copy()
        self.sector_weights = self.sector_weights.merge(overview, on = 'Symbol_ID', how = 'left').set_index('Symbol_ID')
        
        self.sector_weights = self.sector_weights.rename(columns = {'Total_Value': 'Amount'})
        self.sector_weights['Amount'] = pd.to_numeric(self.sector_weights['Amount'], errors='coerce')

        # Calculate portfolio-weighted sector exposures
        tot_val = self.sector_weights['Amount'].sum()
        sector_cols = [col for col in self.sector_weights.columns if col not in ['Amount', 'Date_ID']]
        
        self.weights = self.sector_weights[sector_cols].multiply(self.sector_weights['Amount'] / tot_val, axis = 0)
        self.weights = self.weights.sum(axis = 0)

        self.weights = self.weights.reset_index() 
        self.weights.columns = ['Sector', 'Weight']

        # Return the data frame of sector weights 
        return self.weights.to_json(orient = 'records')

    # The next function we are going to define is to retrieve the asset classes of the holdings in the portfolio
    def get_etf_asset_weights(self):

        # Create an empty dictionary to store the asset classes and define a for loop
        asset_classes = [] # Initialize a new list 

        for ticker in self.tickers:
            etf = yf.Ticker(ticker)
            info = etf.funds_data.asset_classes
                
            # Now, we are going to convert the info into a dataframe
            info = pd.DataFrame([info], columns = list(info.keys()))
            info['Symbol_ID'] = ticker
            asset_classes.append(info) # Append it to the list

        # Now, we need to concatenate all the data frames into one list
        self.asset_classes = pd.concat(asset_classes, ignore_index = True)
        return self.asset_classes # Returns the data 
    
    # Define a new function to calculate the aggregate asset class weights
    def get_portfolio_class_weights(self, overview = None, asset_classes = None ): 

        # Evaluate if overview is none 
        if overview is None:
            overview = (self.data['Portfolio_Overview'].loc[self.data['Portfolio_Overview']['Date_ID'] == self.data['Portfolio_Overview']['Date_ID'].max()]
                        [['Symbol_ID', 'Total_Value']])
        else:
            overview = overview[['Symbol_ID', 'Total_Value']]

        # Properly assign the asset classes data object
        if asset_classes is None:
            final_df = self.asset_classes 
        else:
            final_df = asset_classes 

        # Merge the final dataframe onto the overview object
        final_df = final_df.merge(overview, left_on = 'Symbol_ID', right_on = 'Symbol_ID', how = 'left')

        # Now, we need to calculate the overall weights of each asset class in the portfolio
        asset_class = [col for col in final_df.columns if col not in ['Symbol_ID', 'Total_Value', 'Date_ID']]
        final_df['Total_Value']= pd.to_numeric(final_df['Total_Value'], errors = 'coerce')

        # Calculate portfolio-level weights in one shot (no nested loop needed)
        total_portfolio_value = final_df['Total_Value'].sum()
        for asset in asset_class:
            final_df[asset + '_Weight'] = (final_df[asset] * final_df['Total_Value']) / total_portfolio_value

        # Keep only Symbol_ID and weight columns
        weight_cols = [col for col in final_df.columns if col.endswith('_Weight')]
        final_df = final_df[['Symbol_ID'] + weight_cols]

        # Now, we need to rename the columns to be easier to read
        final_df = final_df.rename(columns = {'cashPosition_Weight': 'Cash_Weight', 'stockPosition_Weight': 'Stock_Weight', 
                                            'bondPosition_Weight': 'Bond_Weight', 'preferredPosition_Weight': 'Preferred_Weight',
                                            'convertiblePosition_Weight': 'Convertible_Weight', 'otherPosition_Weight': 'Other_Weight'})
        
        # Now, we are going to sum the values
        self.result = final_df.drop(columns = ['Symbol_ID']).sum().reset_index()
        self.result.columns = ['Asset_Class', 'Weight']

        # Now, we need to return the final object
        return self.result.to_json(orient = 'records')

    # =========================================================================================
    # SHINY APP: BUY / SELL, RECOMMENDATIONS
    # =========================================================================================

    # Define a function to determine the best buy or sell (NOTE: DOES NOT USE SELF B/C IT IS RUN IN the R SHINY APP, NOT PYTHON)
    def best_buy_sell(self, hypo_weights, sector_weights = None, asset_weights = None):

        # Write an if statement to evaluate if we are going to use the sector or asset weights (depending on where it is called within the shiny app)
        if sector_weights is None:
            individual_weights = asset_weights.rename(columns = {'cashPosition': 'Cash_Weight', 'stockPosition': 'Stock_Weight', 'bondPosition': 'Bond_Weight', 
                                                                 'preferredPosition': 'Preferred_Weight','convertiblePosition': 'Convertible_Weight', 
                                                                 'otherPosition': 'Other_Weight'})
        else:
            individual_weights = sector_weights

        # Wrap the entire thing in an if statement 
        if len(hypo_weights[hypo_weights['Weight'] > float(os.getenv('OVERWEIGHT')) / 100]) > 0: 

            # Find sectors exceeding the 20% threshold
            sector_overweight = hypo_weights[hypo_weights['Weight'] > float(os.getenv('OVERWEIGHT')) / 100]
            etf_scores = {} # New dictionary to hold the analyzed data 

            # Calculate a score for each ETF
            for ticker in self.tickers:
                etf_data = individual_weights[individual_weights['Symbol_ID'] == ticker]

                # Skip if ETF not found
                if etf_data.empty:
                    continue
                score = 0

                # Loop through all overweight sectors
                for _, row in sector_overweight.iterrows():
                    sector = row['Sector'] if sector_weights is not None else row['Asset_Class']
                    overweight_amount = row['Weight'] - (float(os.getenv('OVERWEIGHT')) / 100) # Amount by which the sector is overweight

                    # Add weighted penalty
                    score += (etf_data[sector].iloc[0] * overweight_amount)
                etf_scores[ticker] = score

            # Best sell = highest score
            best_sell = max(etf_scores, key = etf_scores.get)

            # Best buy = lowest score
            best_buy = min(etf_scores, key=etf_scores.get)
            return {'Best_Sell': best_sell,'Best_Buy': best_buy}

        # Provide the corresponding else block
        else:
            return {'Best_Sell': 'Not Applicable', 'Best_Buy': 'Not Applicable'}

    # Define another function to identify the main sector (highest concentration) for each ticker 
    def primary_sector(self):

        # Initialize a new dictionary
        largest_sectors = {} 

        # Get the sector weights data 
        sectors = self.data['Sector_Weights']
        for ticker in self.tickers:

            # Get only the numeric cols
            num_cols = [col for col in sectors.columns if col != 'Symbol_ID']
            row  = sectors[sectors['Symbol_ID'] == ticker]

            # Provide some error handling
            if row.empty:
                largest_sectors[ticker] = None
                continue

            # Find the sector in the table that is the largest per ticker 
            biggest_sector = row[num_cols].iloc[-1].idxmax()
            biggest_sector = biggest_sector.replace('_', ' ').title() 
            largest_sectors[ticker] = biggest_sector

        # Convert this to a data frame and return it
        largest_sectors_df = (pd.DataFrame.from_dict(largest_sectors, orient = 'index', columns = ['Primary_Sector'])
                        .reset_index().rename(columns = {'index': 'Symbol_ID'}))
        return largest_sectors_df.to_json(orient = 'records')

    # Define a new function to calculate the portfolio value at any given month EXCLUDING cash additions
    def true_portfolio_value(self):

        # Filter to Buy/Sell only — dividends are portfolio-generated, not new capital
        buy_sell = self.data['Transactions'][self.data['Transactions']['Transaction_Type'].isin(['Buy', 'Sell'])]
        trans_grouped = buy_sell.groupby('Date_ID')['Amount'].sum().reset_index()
        trans_grouped = trans_grouped.sort_values('Date_ID')
        trans_grouped['Amount'] = trans_grouped['Amount'].cumsum()  # Running total of contributions

        # Ensure Total_Value is numeric before summing
        self.data['Portfolio_Overview']['Total_Value'] = pd.to_numeric(self.data['Portfolio_Overview']['Total_Value'], errors = 'coerce')
        portfolio_val = self.data['Portfolio_Overview'].groupby('Date_ID')['Total_Value'].sum().reset_index()

        # Merge and calculate
        self.merged = portfolio_val.merge(trans_grouped, on = 'Date_ID', how = 'left').rename(columns = {'Total_Value': 'Portfolio_Value', 'Amount': 'Cash_Additions'})
        self.merged['Cash_Additions'] = pd.to_numeric(self.merged['Cash_Additions'], errors='coerce').fillna(0)

        self.merged = self.merged.sort_values('Date_ID')
        self.merged['Cash_Additions'] = self.merged['Cash_Additions'].ffill()  # carry last cumulative total forward if a month has no transactions
        self.merged['True_Portfolio_Value'] = self.merged['Portfolio_Value'] + self.merged['Cash_Additions']

        # Now, we are going to return the merged object
        return self.merged.to_json(orient = 'records')

    # Define a new function to parse the cost basis PDF (only will run when called explicitly) - RUN ONCE ON SETUP
    def parse_costbasis_pdf(self):

        # Keep only the holdings section: stop at the transactions header
        lines = []; csv_path = os.getenv('DWN_PATH')
        with open(csv_path) as f:

            # Write a for loop to iterate over the lines in the file and stop when we reach the transactions header
            for line in f:
                if line.startswith('Account Number') and 'Trade Date' in line:
                    break
                lines.append(line)

        # Append the lines to a new CSV and read it into a data frame 
        holdings = pd.read_csv(io.StringIO(''.join(lines)))
        tickers = set(holdings['Symbol'].dropna().astype(str).str.strip().str.upper())

        # Define an object to hold output and open the PDF
        structured_results = []
        with pdfplumber.open(self.pdf_path) as pdf:
            pages = pdf.pages

            # Now, we are going to iterate over each page and extract the words
            for page in pages:
                words = page.extract_words()
                for word in words:
                    ticker = word['text'].strip().upper()

                    # Evaluate if ticker is in tickers, and if not, move on
                    if ticker not in tickers:
                        continue # Moves to the next iteration if the condition is not met 
                    ticker_y = word['top']
                    row_words = [w for w in words if abs(w['top'] - ticker_y) <= 5]

                    if len(row_words) <= 4:
                        continue

                    # Now, we need to sort the row words from left to right
                    row_words.sort(key = lambda w: w['x0'])
                    value = row_words[4]['text'].strip()
                    structured_results.append({'Symbol_ID': ticker, 'Updated_Cost_Basis': value})

        # Now, we are going to make that into a data frame
        structured_results_df = pd.DataFrame(structured_results)
        with sqlite3.connect(os.getenv('DB_PATH')) as conn:
            structured_results_df.to_sql('Symbol', conn, if_exists = 'replace', index = False)
        return structured_results_df # Return the object